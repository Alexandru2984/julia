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
