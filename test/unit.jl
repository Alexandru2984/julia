@testset "validation: accepts valid input" begin
    @test JSBL.validate_matrix(Dict("n" => 100)).n == 100
    @test JSBL.validate_monte_carlo_pi(Dict("samples" => 5_000)).samples == 5_000
    hd = JSBL.validate_heat_diffusion(Dict("grid" => 40, "steps" => 100))
    @test hd.grid == 40
    @test hd.steps == 100
    @test JSBL.validate_random_walk(Dict("steps" => 1_000)).steps == 1_000
    @test JSBL.validate_dataframe(Dict("rows" => 10_000)).rows == 10_000
end

@testset "validation: inclusive boundaries" begin
    @test JSBL.validate_matrix(Dict("n" => 10)).n == 10
    @test JSBL.validate_matrix(Dict("n" => 600)).n == 600
    @test JSBL.validate_dataframe(Dict("rows" => 1_000)).rows == 1_000
    @test JSBL.validate_dataframe(Dict("rows" => 750_000)).rows == 750_000
end

@testset "validation: rejects bad input" begin
    @test_throws ArgumentError JSBL.validate_matrix(Dict{String,Any}())          # missing
    @test_throws ArgumentError JSBL.validate_matrix(Dict("n" => 100.5))          # non-integer
    @test_throws ArgumentError JSBL.validate_matrix(Dict("n" => "100"))          # wrong type
    @test_throws ArgumentError JSBL.validate_matrix(Dict("n" => 9))              # below min
    @test_throws ArgumentError JSBL.validate_matrix(Dict("n" => 601))            # above max
    @test_throws ArgumentError JSBL.validate_heat_diffusion(Dict("grid" => 40))  # missing steps
    @test_throws ArgumentError JSBL.validate_random_walk(Dict("steps" => 100_001))
end

@testset "benchmarks: matrix" begin
    m = JSBL.run_matrix(50)
    @test JSBL.multiply_by_columns([1.0 2; 3 4], [5.0 6; 7 8]) == [19.0 22; 43 50]
    @test JSBL.multiply_by_rows([1.0 2; 3 4], [5.0 6; 7 8]) == [19.0 22; 43 50]
    @test m["benchmark"] == "matrix"
    @test m["result"]["matrix_shape"] == "50x50"
    @test isfinite(m["result"]["checksum"])
    @test m["duration_ms"] >= 0
end

@testset "benchmarks: monte carlo pi" begin
    mc = JSBL.run_monte_carlo_pi(50_000)
    @test mc["benchmark"] == "monte-carlo-pi"
    @test abs(mc["result"]["pi_estimate"] - pi) < 0.1   # ~13σ, never flaky
    @test length(mc["chart"]["labels"]) == length(mc["chart"]["data"])
end

@testset "benchmarks: heat diffusion" begin
    hd = JSBL.run_heat_diffusion(20, 50)
    @test 0.0 <= hd["result"]["average_temperature"] <= 1.0
    @test hd["result"]["max_temperature"] <= 1.0
    @test length(hd["chart"]["heatmap"]) == 20
    @test length(hd["chart"]["heatmap"][1]) == 20
end

@testset "benchmarks: random walk" begin
    rw = JSBL.run_random_walk(5_000)
    @test rw["result"]["distance_from_origin"] >= 0
    @test length(rw["chart"]["x"]) == length(rw["chart"]["y"])
end

@testset "benchmarks: dataframe" begin
    dfr = JSBL.run_dataframe(20_000)
    @test dfr["result"]["groups"] >= 1
    @test 1 <= dfr["result"]["top_group"] <= 20
end

@testset "helpers: identifiers and timestamps" begin
    @test length(JSBL.new_access_token()) == 48
    @test occursin(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", JSBL.new_public_id())
    @test endswith(JSBL.utc_timestamp(), "Z")
end

@testset "helpers: benchmark concurrency leaves a thread for HTTP" begin
    # Always reserve one thread for the event loop (nthreads-1), but never
    # drop below 1, and never exceed the configured limit.
    @test JSBL.thread_capped(2, 2) == 1   # prod default: 2 threads -> 1 benchmark
    @test JSBL.thread_capped(2, 3) == 2   # 3 threads -> full configured concurrency
    @test JSBL.thread_capped(8, 4) == 3   # capped by threads, not config
    @test JSBL.thread_capped(2, 1) == 1   # single thread -> at least 1
    @test JSBL.thread_capped(1, 8) == 1   # never exceed configured
    @test JSBL.thread_capped(4, 12) == 4  # plenty of threads -> use configured
end

@testset "helpers: env-driven limits are clamped" begin
    withenv("MAX_QUEUED_JOBS" => "9999") do
        @test JSBL.max_queued_jobs() == 500
    end
    withenv("MAX_QUEUED_JOBS" => "0") do
        @test JSBL.max_queued_jobs() == 1
    end
    withenv("MAX_QUEUED_JOBS" => "garbage") do
        @test JSBL.max_queued_jobs() == 50
    end
    withenv("MAX_CONCURRENT_BENCHMARKS" => "100") do
        @test JSBL.max_concurrent_benchmarks() == 8
    end
    withenv("RUN_RETENTION" => "10") do
        @test JSBL.retention_limit() == 100
    end
end

@testset "benchmarks: every variant does the same work" begin
    @test JSBL.diffuse_by_columns(20, 30) == JSBL.diffuse_by_rows(20, 30)
    group, value, weight = [1, 2, 1], [1.0, 5.0, 3.0], [1.0, 1.0, 2.0]
    sums, means, weights, rows = JSBL.aggregate_loop(group, value, weight)
    @test sums[1:2] == [4.0, 5.0]
    @test means[1:2] == [2.0, 5.0]
    @test weights[1] == 1.5
    @test rows[1:2] == [2, 1]
    @test abs(4 * JSBL.count_inside(200_000) / 200_000 - pi) < 0.05
    @test abs(4 * JSBL.count_inside_vectorised(200_000) / 200_000 - pi) < 0.05
end

@testset "benchmarks: results carry repeated samples and a verdict" begin
    for result in (JSBL.run_matrix(20), JSBL.run_monte_carlo_pi(2_000), JSBL.run_heat_diffusion(12, 5),
                   JSBL.run_random_walk(100), JSBL.run_dataframe(1_000))
        @test length(result["variants"]) >= 2
        @test !isempty(result["question"])
        @test !isempty(result["verdict"])
        @test result["duration_ms"] == round(result["variants"][1]["median_ms"]; digits = 3)
        for v in result["variants"]
            @test length(v["samples_ms"]) >= JSBL.MIN_SAMPLES
            @test v["min_ms"] <= v["q1_ms"] <= v["median_ms"] <= v["q3_ms"]
        end
    end
end

@testset "benchmarks: the verdict only names a clear winner" begin
    v(name, times) = JSBL.variant(name, times, 0)
    clear = JSBL.verdict([v("Column order", [1.0, 1.1, 1.2]), v("Row order", [4.0, 4.4, 5.0])])
    @test clear == "Column order ran 4.0 times faster than row order."
    noisy = JSBL.verdict([v("A", [1.0, 5.0, 9.0]), v("B", [2.0, 6.0, 9.0])])
    @test startswith(noisy, "Too close to call")
end

@testset "helpers: job tokens do not follow the seeded RNG" begin
    JSBL.Random.seed!(1); a = JSBL.new_access_token()
    JSBL.Random.seed!(1); b = JSBL.new_access_token()
    @test a != b
end
