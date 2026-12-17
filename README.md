# advcopy

Pure SQL / PL/pgSQL PostgreSQL extension for streaming tables and query results directly to and from Amazon S3 (or S3-compatible storage) and remote hosts over SSH—with no temporary disk files and no Python/Perl extension dependencies.

## Requirements

* **PostgreSQL 15–19**
* Caller must be a superuser or belong to the `pg_execute_server_program` role
* `aws` CLI v2 installed and configured on the PostgreSQL server host (for S3 transfers)
* `ssh` with key-based (`BatchMode`) authentication on the PostgreSQL server host (for `export_to_ip`)

## Installation

```sh
make
sudo make install
```

Enable in PostgreSQL:

```sql
CREATE EXTENSION advcopy;
```

## Usage

### Export query or table to S3

```sql
SELECT advcopy.export_to_s3(
    'SELECT * FROM table_name WHERE col = ''xyz''',
    's3://my-bucket/path/to/export.csv'
);

-- Custom COPY options
SELECT advcopy.export_to_s3(
    'public.table_name',
    's3://my-bucket/path/to/export.tsv',
    'FORMAT text'
);
```

*(Legacy 3-argument `advcopy.import_to_s3(query, file_name, s3_url)` is retained as a compatibility wrapper.)*

### Import from S3 into a table

```sql
SELECT advcopy.import_from_s3(
    'public.table_name',
    's3://my-bucket/path/to/import.csv'
);
```

### Export query or table to a remote host over SSH

```sql
SELECT advcopy.export_to_ip(
    'SELECT * FROM table_name WHERE col = ''xyz''',
    'export.csv',
    'user@10.0.0.5',
    '/var/tmp/exports'
);
```

## Optional Settings (PostgreSQL GUCs)

* `advcopy.endpoint_url` — custom S3-compatible endpoint URL (MinIO, R2, LocalStack):
  ```sql
  SET advcopy.endpoint_url = 'https://s3.internal.example.com';
  ```
* `advcopy.expected_size` — expected stream size in bytes for `aws s3 cp` uploads larger than 50 GB
* `advcopy.aws_bin` — path to `aws` binary (default: `aws`)
* `advcopy.ssh_bin` — path to `ssh` binary (default: `ssh`)
