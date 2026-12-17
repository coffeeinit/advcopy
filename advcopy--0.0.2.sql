-- Clean-room advcopy implementation in Pure SQL + PL/pgSQL
-- Copyright (c) 2026 <Your Name>

CREATE SCHEMA IF NOT EXISTS advcopy;

-- POSIX shell single-quote helper
CREATE OR REPLACE FUNCTION advcopy._sh_quote (
    p_arg text
) RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
    SELECT $q$'$q$ || replace(p_arg, $q$'$q$, $sh$'\''$sh$) || $q$'$q$;
$$;

-- Import data directly from S3 stream into an existing table
CREATE OR REPLACE FUNCTION advcopy.import_from_s3 (
    target_table text,
    s3_url text,
    copy_options text DEFAULT 'FORMAT csv, HEADER true'
) RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_rel          regclass;
    v_opts         text;
    v_aws_bin      text;
    v_endpoint_url text;
    v_cmd          text;
    v_rows         bigint;
BEGIN
    IF target_table IS NULL OR btrim(target_table) = '' THEN
        RAISE EXCEPTION 'target_table must not be empty';
    END IF;
    IF s3_url IS NULL OR s3_url !~ '^s3://[A-Za-z0-9._-]+/.+$' OR s3_url ~ '[\r\n]' THEN
        RAISE EXCEPTION 'Invalid S3 URL (expected s3://bucket/key): %', s3_url;
    END IF;

    v_opts := COALESCE(NULLIF(btrim(copy_options), ''), 'FORMAT csv, HEADER true');
    IF v_opts !~ '^[A-Za-z0-9_,\s''().=-]+$' OR v_opts ~ '(;|--|/\*|\*/)' THEN
        RAISE EXCEPTION 'Invalid copy_options: %', v_opts;
    END IF;

    v_rel := target_table::regclass;

    v_aws_bin := COALESCE(NULLIF(btrim(current_setting('advcopy.aws_bin', true)), ''), 'aws');
    IF v_aws_bin !~ '^[A-Za-z0-9._/@+-]+$' OR v_aws_bin LIKE '-%' THEN
        RAISE EXCEPTION 'Invalid advcopy.aws_bin setting: %', v_aws_bin;
    END IF;

    v_endpoint_url := NULLIF(btrim(current_setting('advcopy.endpoint_url', true)), '');
    IF v_endpoint_url IS NOT NULL AND (v_endpoint_url !~ '^https?://[^\s]+$' OR v_endpoint_url ~ '[\r\n]') THEN
        RAISE EXCEPTION 'Invalid advcopy.endpoint_url setting: %', v_endpoint_url;
    END IF;

    v_cmd := advcopy._sh_quote(v_aws_bin) || ' s3 cp --only-show-errors';
    IF v_endpoint_url IS NOT NULL THEN
        v_cmd := v_cmd || ' --endpoint-url ' || advcopy._sh_quote(v_endpoint_url);
    END IF;
    v_cmd := v_cmd || ' -- ' || advcopy._sh_quote(s3_url) || ' -';

    EXECUTE format('COPY %s FROM PROGRAM %L WITH (%s)', v_rel, v_cmd, v_opts);
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RETURN v_rows;
END;
$$;

-- Export a query or table directly to an S3 stream
CREATE OR REPLACE FUNCTION advcopy.export_to_s3 (
    query text,
    s3_url text,
    copy_options text DEFAULT 'FORMAT csv, HEADER true'
) RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_clean_query   text;
    v_source_sql    text;
    v_opts          text;
    v_aws_bin       text;
    v_endpoint_url  text;
    v_expected_size text;
    v_cmd           text;
    v_rows          bigint;
BEGIN
    IF query IS NULL OR btrim(query) = '' THEN
        RAISE EXCEPTION 'query must not be empty';
    END IF;
    IF s3_url IS NULL OR s3_url !~ '^s3://[A-Za-z0-9._-]+/.+$' OR s3_url ~ '[\r\n]' THEN
        RAISE EXCEPTION 'Invalid S3 URL (expected s3://bucket/key): %', s3_url;
    END IF;

    v_opts := COALESCE(NULLIF(btrim(copy_options), ''), 'FORMAT csv, HEADER true');
    IF v_opts !~ '^[A-Za-z0-9_,\s''().=-]+$' OR v_opts ~ '(;|--|/\*|\*/)' THEN
        RAISE EXCEPTION 'Invalid copy_options: %', v_opts;
    END IF;

    v_clean_query := regexp_replace(btrim(query), ';\s*$', '');
    IF v_clean_query ~* '^(SELECT|WITH|VALUES|TABLE)\b' THEN
        v_source_sql := '(' || v_clean_query || ')';
    ELSE
        v_source_sql := v_clean_query::regclass::text;
    END IF;

    v_aws_bin := COALESCE(NULLIF(btrim(current_setting('advcopy.aws_bin', true)), ''), 'aws');
    IF v_aws_bin !~ '^[A-Za-z0-9._/@+-]+$' OR v_aws_bin LIKE '-%' THEN
        RAISE EXCEPTION 'Invalid advcopy.aws_bin setting: %', v_aws_bin;
    END IF;

    v_endpoint_url := NULLIF(btrim(current_setting('advcopy.endpoint_url', true)), '');
    IF v_endpoint_url IS NOT NULL AND (v_endpoint_url !~ '^https?://[^\s]+$' OR v_endpoint_url ~ '[\r\n]') THEN
        RAISE EXCEPTION 'Invalid advcopy.endpoint_url setting: %', v_endpoint_url;
    END IF;

    v_expected_size := NULLIF(btrim(current_setting('advcopy.expected_size', true)), '');
    IF v_expected_size IS NOT NULL AND v_expected_size !~ '^[0-9]+$' THEN
        RAISE EXCEPTION 'Invalid advcopy.expected_size setting (bytes expected): %', v_expected_size;
    END IF;

    v_cmd := advcopy._sh_quote(v_aws_bin) || ' s3 cp --only-show-errors';
    IF v_endpoint_url IS NOT NULL THEN
        v_cmd := v_cmd || ' --endpoint-url ' || advcopy._sh_quote(v_endpoint_url);
    END IF;
    IF v_expected_size IS NOT NULL THEN
        v_cmd := v_cmd || ' --expected-size ' || advcopy._sh_quote(v_expected_size);
    END IF;
    v_cmd := v_cmd || ' -- - ' || advcopy._sh_quote(s3_url);

    EXECUTE format('COPY %s TO PROGRAM %L WITH (%s)', v_source_sql, v_cmd, v_opts);
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RETURN v_rows;
END;
$$;

-- Legacy 3-argument compatibility wrapper
CREATE OR REPLACE FUNCTION advcopy.import_to_s3 (
    query text,
    file_name text,
    endpoint_url text
) RETURNS bigint
LANGUAGE sql
AS $$
    SELECT advcopy.export_to_s3(query, endpoint_url);
$$;

-- Stream a query or table directly to a file on a remote host via SSH
CREATE OR REPLACE FUNCTION advcopy.export_to_ip (
    query text,
    file_name text,
    host text,
    folder text,
    copy_options text DEFAULT 'FORMAT csv, HEADER true'
) RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_clean_query text;
    v_source_sql  text;
    v_opts        text;
    v_ssh_bin     text;
    v_dest_folder text;
    v_remote_cmd  text;
    v_cmd         text;
    v_rows        bigint;
BEGIN
    IF query IS NULL OR btrim(query) = '' THEN
        RAISE EXCEPTION 'query must not be empty';
    END IF;
    IF file_name IS NULL OR file_name !~ '^[A-Za-z0-9._-]+$' OR file_name IN ('.', '..') THEN
        RAISE EXCEPTION 'Invalid file_name (plain filename only): %', file_name;
    END IF;
    IF host IS NULL OR host !~ '^[A-Za-z0-9._:@-]+$' OR host LIKE '-%' THEN
        RAISE EXCEPTION 'Invalid host: %', host;
    END IF;
    IF folder IS NULL OR btrim(folder) = '' OR folder LIKE '-%' OR folder ~ '[\r\n]' THEN
        RAISE EXCEPTION 'Invalid folder: %', folder;
    END IF;

    v_opts := COALESCE(NULLIF(btrim(copy_options), ''), 'FORMAT csv, HEADER true');
    IF v_opts !~ '^[A-Za-z0-9_,\s''().=-]+$' OR v_opts ~ '(;|--|/\*|\*/)' THEN
        RAISE EXCEPTION 'Invalid copy_options: %', v_opts;
    END IF;

    v_clean_query := regexp_replace(btrim(query), ';\s*$', '');
    IF v_clean_query ~* '^(SELECT|WITH|VALUES|TABLE)\b' THEN
        v_source_sql := '(' || v_clean_query || ')';
    ELSE
        v_source_sql := v_clean_query::regclass::text;
    END IF;

    v_ssh_bin := COALESCE(NULLIF(btrim(current_setting('advcopy.ssh_bin', true)), ''), 'ssh');
    IF v_ssh_bin !~ '^[A-Za-z0-9._/@+-]+$' OR v_ssh_bin LIKE '-%' THEN
        RAISE EXCEPTION 'Invalid advcopy.ssh_bin setting: %', v_ssh_bin;
    END IF;

    v_dest_folder := regexp_replace(folder, '/+$', '');
    v_remote_cmd  := 'cat > ' || advcopy._sh_quote(v_dest_folder || '/' || file_name);
    v_cmd := advcopy._sh_quote(v_ssh_bin)
          || ' -o BatchMode=yes -- '
          || advcopy._sh_quote(host)
          || ' '
          || advcopy._sh_quote(v_remote_cmd);

    EXECUTE format('COPY %s TO PROGRAM %L WITH (%s)', v_source_sql, v_cmd, v_opts);
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RETURN v_rows;
END;
$$;