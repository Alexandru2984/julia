@testset "storage: job access requires the matching token" begin
    with_fresh_db() do
        job = JSBL.create_job!("matrix", "{\"n\":50}", "50x50")
        @test JSBL.get_job(job["public_id"], job["access_token"]) !== nothing
        # Wrong token must not return the job (no token-less lookup).
        @test JSBL.get_job(job["public_id"], "not-the-token") === nothing
        @test JSBL.get_job(job["public_id"], "") === nothing
        # Unknown id, even with a real-looking token, returns nothing.
        @test JSBL.get_job("00000000-0000-0000-0000-000000000000", job["access_token"]) === nothing
    end
end

@testset "storage: job summaries never leak token, input, or result" begin
    with_fresh_db() do
        job = JSBL.create_job!("matrix", "{\"n\":50}", "50x50")
        JSBL.complete_job!(job["id"], 12.5, "{\"result\":{\"checksum\":1}}")
        for summary in JSBL.recent_jobs(20)
            @test !haskey(summary, "access_token")
            @test !haskey(summary, "input")
            @test !haskey(summary, "result")
            @test haskey(summary, "id")
            @test haskey(summary, "status")
        end
    end
end

@testset "storage: job lifecycle transitions" begin
    with_fresh_db() do
        job = JSBL.create_job!("matrix", "{\"n\":50}", "50x50")
        @test JSBL.get_job(job["public_id"], job["access_token"])["status"] == "queued"
        JSBL.mark_job_running!(job["id"])
        @test JSBL.get_job(job["public_id"], job["access_token"])["status"] == "running"
        JSBL.complete_job!(job["id"], 12.5, "{\"result\":{\"checksum\":1}}")
        done = JSBL.get_job(job["public_id"], job["access_token"])
        @test done["status"] == "done"
        @test done["duration_ms"] == 12.5
        @test done["finished_at"] !== nothing
    end
end

@testset "storage: create_job! enforces the queue limit" begin
    with_fresh_db() do
        withenv("MAX_QUEUED_JOBS" => "2") do
            JSBL.create_job!("matrix", "{}", "a")
            JSBL.create_job!("matrix", "{}", "b")
            @test JSBL.active_job_count() == 2
            @test_throws JSBL.QueueFullError JSBL.create_job!("matrix", "{}", "c")
        end
    end
end

@testset "storage: restart marks incomplete jobs as failed" begin
    with_fresh_db() do
        job = JSBL.create_job!("matrix", "{}", "x")
        JSBL.mark_job_running!(job["id"])
        JSBL.init_storage!()  # simulate a service restart
        fetched = JSBL.get_job(job["public_id"], job["access_token"])
        @test fetched["status"] == "failed"
        @test fetched["error"] !== nothing
    end
end

@testset "storage: fail_job truncates oversized error messages" begin
    with_fresh_db() do
        job = JSBL.create_job!("matrix", "{}", "x")
        JSBL.fail_job!(job["id"], repeat("e", 5000))
        fetched = JSBL.get_job(job["public_id"], job["access_token"])
        @test fetched["status"] == "failed"
        @test length(fetched["error"]) <= 600
    end
end

@testset "pool: reuse, bound, and stale-connection handling" begin
    counter = Ref(0)
    closed = Set{Int}()
    opener = () -> (counter[] += 1; FakeConn(counter[], true))
    validate = c -> c.alive
    closer = c -> (push!(closed, c.id); nothing)
    pool = JSBL.ConnectionPool(opener, validate, closer, 2)

    # First checkout opens a new connection; checkin returns it to the pool;
    # the next checkout reuses it (validate passes, no new open).
    c1 = JSBL.checkout!(pool)
    @test c1.id == 1
    JSBL.checkin!(pool, c1)
    c1_again = JSBL.checkout!(pool)
    @test c1_again === c1
    @test counter[] == 1

    # A second concurrent checkout opens a distinct connection.
    c2 = JSBL.checkout!(pool)
    @test c2.id == 2
    @test counter[] == 2

    # discard! closes the connection and frees its slot.
    JSBL.discard!(pool, c2)
    @test 2 in closed

    # A connection that died while idle fails validation on checkout and is
    # dropped and replaced with a fresh one.
    JSBL.checkin!(pool, c1_again)
    c1_again.alive = false
    c3 = JSBL.checkout!(pool)
    @test c3.id == 3
    @test 1 in closed
end

@testset "pool: DB_POOL_SIZE is clamped" begin
    withenv("DB_POOL_SIZE" => "999") do
        @test JSBL.db_pool_size() == 16
    end
    withenv("DB_POOL_SIZE" => "0") do
        @test JSBL.db_pool_size() == 1
    end
    withenv("DB_POOL_SIZE" => "junk") do
        @test JSBL.db_pool_size() == 4
    end
end

@testset "storage: runs insert/read roundtrip" begin
    with_fresh_db() do
        @test JSBL.run_count() == 0
        JSBL.insert_run!("matrix", "50x50", 12.345, "{\"checksum\":1}")
        @test JSBL.run_count() == 1
        runs = JSBL.recent_runs(20)
        @test length(runs) == 1
        @test runs[1]["benchmark_type"] == "matrix"
        @test runs[1]["input_size"] == "50x50"
        @test runs[1]["duration_ms"] == 12.345
    end
end

@testset "storage: shared runs are readable by public id only" begin
    with_fresh_db() do
        id = JSBL.insert_run!("matrix", "50x50", 1.5, "{\"checksum\":1}", "{\"verdict\":\"ok\"}")
        @test occursin(r"^[0-9A-Za-z]{12}$", id)
        run = JSBL.get_run(id)
        @test run["benchmark_type"] == "matrix"
        @test run["result"]["checksum"] == 1
        @test run["details"]["verdict"] == "ok"
        @test JSBL.recent_runs(5)[1]["public_id"] == id
        @test JSBL.get_run("doesnotexist") === nothing
    end
end

@testset "storage: a database from before shareable links is upgraded in place" begin
    mktempdir() do dir
        withenv("JULIA_BENCH_DATA_DIR" => dir, "DATABASE_URL" => nothing) do
            JSBL.with_connection() do db
                JSBL.run_sql(db, "CREATE TABLE benchmark_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, benchmark_type TEXT NOT NULL, input_size TEXT NOT NULL, duration_ms REAL NOT NULL, result_summary TEXT NOT NULL, created_at TEXT NOT NULL)")
                JSBL.run_sql(db, "INSERT INTO benchmark_runs (benchmark_type, input_size, duration_ms, result_summary, created_at) VALUES (?, ?, ?, ?, ?)", ("matrix", "10x10", 1.0, "{}", "2026-05-02T00:00:00.000Z"))
            end
            JSBL.init_storage!()
            JSBL.init_storage!()   # running it twice is harmless
            old = only(JSBL.recent_runs(5))
            @test old["public_id"] === nothing
            id = JSBL.insert_run!("matrix", "20x20", 1.0, "{}")
            @test JSBL.get_run(id)["details"] === nothing
            @test JSBL.run_count() == 2
        end
    end
end

@testset "storage: SQLite connections wait for each other" begin
    with_fresh_db() do
        # Counting must not leave a read open: an insert after it would then start
        # from an old snapshot, which SQLite refuses without waiting.
        JSBL.with_connection() do first
            JSBL.active_job_count_conn(first)
            JSBL.create_job!("random-walk", "{}", "a")
            JSBL.run_sql(first, "UPDATE benchmark_jobs SET status = 'failed'")
            @test JSBL.active_job_count() == 0
        end
    end
    with_fresh_db() do
        withenv("MAX_QUEUED_JOBS" => "500") do
            tasks = [Threads.@spawn(for _ in 1:40; JSBL.create_job!("random-walk", "{}", "a"); JSBL.recent_runs(); end) for _ in 1:4]
            foreach(wait, tasks)
            @test JSBL.active_job_count() == 160
        end
    end
end
