# Production runs on Postgres while the other tests use SQLite. Point
# TEST_DATABASE_URL at an empty, disposable database to cover the real backend.
if !haskey(ENV, "TEST_DATABASE_URL")
    @info "TEST_DATABASE_URL is not set, skipping the Postgres tests"
else
    withenv("DATABASE_URL" => ENV["TEST_DATABASE_URL"]) do
        JSBL.with_connection() do db
            tables = [row.table_name for row in JSBL.run_sql(db, "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'")]
            isempty(tables) || error("Refusing to test against a database that already has tables")
            # The runs table exactly as production had it before shareable links.
            JSBL.run_sql(db, "CREATE TABLE benchmark_runs (id BIGSERIAL PRIMARY KEY, benchmark_type TEXT NOT NULL, input_size TEXT NOT NULL, duration_ms DOUBLE PRECISION NOT NULL, result_summary TEXT NOT NULL, created_at TEXT NOT NULL)")
            JSBL.run_sql(db, "INSERT INTO benchmark_runs (benchmark_type, input_size, duration_ms, result_summary, created_at) VALUES (?, ?, ?, ?, ?)", ("matrix", "10x10", 1.0, "{}", "2026-05-02T00:00:00.000Z"))
        end
        JSBL.init_storage!()
        JSBL.init_storage!()

        @testset "postgres: existing runs survive the upgrade" begin
            old = only(JSBL.recent_runs(5))
            @test old["input_size"] == "10x10"
            @test old["public_id"] === nothing
        end

        @testset "postgres: runs" begin
            id = JSBL.insert_run!("matrix", "50x50", 1.5, "{\"checksum\":1}", "{\"verdict\":\"ok\"}")
            @test JSBL.get_run(id)["details"]["verdict"] == "ok"
            bare = JSBL.insert_run!("matrix", "50x50", 1.5, "{}")
            @test JSBL.get_run(bare)["details"] === nothing
            @test JSBL.get_run("doesnotexist") === nothing
            @test JSBL.run_count() == 3
        end

        @testset "postgres: jobs" begin
            job = JSBL.create_job!("matrix", "{\"n\":50}", "50x50")
            @test JSBL.get_job(job["public_id"], "wrong") === nothing
            JSBL.mark_job_running!(job["id"])
            @test JSBL.active_job_count() == 1
            JSBL.complete_job!(job["id"], 2.5, "{\"a\":1}")
            done = JSBL.get_job(job["public_id"], job["access_token"])
            @test done["status"] == "done"
            @test done["result"]["a"] == 1
            failed = JSBL.create_job!("matrix", "{}", "x")
            JSBL.fail_job!(failed["id"], "boom")
            @test JSBL.get_job(failed["public_id"], failed["access_token"])["error"] == "boom"
            @test length(JSBL.recent_jobs(10)) == 2
        end

        @testset "postgres: retention" begin
            withenv("RUN_RETENTION" => "100") do
                foreach(_ -> JSBL.insert_run!("matrix", "1x1", 1.0, "{}"), 1:110)
                @test JSBL.run_count() == 100
            end
        end
    end
end
