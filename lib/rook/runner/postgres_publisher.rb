# frozen_string_literal: true

require "csv"

module Rook
  module Runner
    # Publishes the reporting tables into a PostgreSQL schema the BI tool reads
    # (ADR 0003, #161). Meant for a database on localhost or a site server.
    #
    # - One transaction per run: every table is dropped, recreated and filled,
    #   any table this run did not produce is dropped, and all of it is
    #   committed together. A failed run rolls back and leaves the previous
    #   tables.
    # - The run log is a table that is appended to, never replaced.
    # - When a read role is configured, it gets USAGE on the schema and SELECT
    #   on each table, and nothing else.
    # - No password is ever read from the site config. libpq finds it the usual
    #   way: the PGPASSWORD variable or the user's pgpass file.
    #
    # The pg gem is required only when this publisher is used.
    class PostgresPublisher
      class PublishError < StandardError; end

      PG_TYPES = { text: "text", integer: "bigint", decimal: "numeric", date: "date" }.freeze

      def initialize(host:, port:, dbname:, user:, schema:, read_role: nil, connection: nil)
        @params = { host: host, port: port, dbname: dbname, user: user }.compact
        @schema = schema
        @read_role = read_role
        @connection = connection
      end

      def describe = "postgres #{@params[:dbname]} schema #{@schema}"

      def publish(tables)
        with_connection do |conn|
          conn.transaction do
            conn.exec("CREATE SCHEMA IF NOT EXISTS #{ident(conn, @schema)}")
            grant_schema(conn)
            tables.each do |name, rows|
              columns = Tables::SCHEMA.fetch(name)
              table = qualified(conn, name)
              conn.exec("DROP TABLE IF EXISTS #{table}")
              conn.exec("CREATE TABLE #{table} (#{column_ddl(conn, columns)})")
              copy_rows(conn, table, columns.keys, rows)
              conn.exec("GRANT SELECT ON #{table} TO #{ident(conn, @read_role)}") if @read_role
            end
            # A table this run did not produce (no published numbers this
            # time) is dropped, so the schema holds exactly this run's set.
            (Tables::SCHEMA.keys - tables.keys).each { |name| conn.exec("DROP TABLE IF EXISTS #{qualified(conn, name)}") }
          end
        end
        describe
      end

      def append_run_log(row)
        with_connection do |conn|
          conn.transaction do
            conn.exec("CREATE SCHEMA IF NOT EXISTS #{ident(conn, @schema)}")
            table = qualified(conn, "run_log")
            conn.exec("CREATE TABLE IF NOT EXISTS #{table} (#{column_ddl(conn, Tables::RUN_LOG)})")
            conn.exec("GRANT SELECT ON #{table} TO #{ident(conn, @read_role)}") if @read_role
            copy_rows(conn, table, Tables::RUN_LOG.keys, [ row ])
          end
        end
      end

      def last_run
        with_connection do |conn|
          exists = conn.exec_params("SELECT to_regclass($1) AS t", [ "#{ident(conn, @schema)}.run_log" ]).first["t"]
          return nil unless exists

          conn.exec("SELECT * FROM #{qualified(conn, 'run_log')} ORDER BY finished_at DESC LIMIT 1").first
        end
      end

      private

      def with_connection
        return yield(@connection) if @connection

        require_pg
        conn = PG.connect(**@params)
        conn.exec("SET client_min_messages TO warning")
        begin
          yield conn
        ensure
          conn.close
        end
      rescue LoadError
        raise PublishError, "the pg gem is not installed; install it or publish to a CSV folder"
      end

      def require_pg
        require "pg"
      end

      def ident(conn, name) = conn.quote_ident(name.to_s)

      def qualified(conn, name) = "#{ident(conn, @schema)}.#{ident(conn, name)}"

      def column_ddl(conn, columns)
        columns.map { |name, type| "#{ident(conn, name)} #{PG_TYPES.fetch(type)}" }.join(", ")
      end

      def grant_schema(conn)
        conn.exec("GRANT USAGE ON SCHEMA #{ident(conn, @schema)} TO #{ident(conn, @read_role)}") if @read_role
      end

      # COPY in CSV format; an unquoted empty field is NULL.
      def copy_rows(conn, table, columns, rows)
        list = columns.map { |c| ident(conn, c) }.join(", ")
        conn.copy_data("COPY #{table} (#{list}) FROM STDIN WITH (FORMAT csv)") do
          rows.each do |row|
            conn.put_copy_data(CSV.generate_line(columns.map { |c| Tables.text(row[c]) }))
          end
        end
      end
    end
  end
end
