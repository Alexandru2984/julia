using DataFrames
using LinearAlgebra
using Random
using Statistics

# Every benchmark asks one question and answers it by timing two or three ways of
# doing the same work. A single timing is mostly noise on a shared server, so each
# variant is repeated and summarised by its median.

struct Benchmark
    title::String
    question::String
    explanation::String
end

const BENCHMARKS = Dict(
    "matrix" => Benchmark(
        "Matrix multiplication",
        "How much does an optimised library beat plain loops?",
        "Multiplies two dense random matrices with OpenBLAS, then with hand-written loops in both memory orders.",
    ),
    "monte-carlo-pi" => Benchmark(
        "Monte Carlo pi",
        "Is vectorised code faster than a loop?",
        "Estimates pi by sampling random points in the unit square and counting points inside the unit circle.",
    ),
    "heat-diffusion" => Benchmark(
        "2D heat diffusion",
        "Does the order of two nested loops matter?",
        "Simulates a simple 2D heat equation stencil over a square grid with fixed hot boundaries.",
    ),
    "random-walk" => Benchmark(
        "Random walk",
        "Do unpredictable branches slow a loop down?",
        "Generates a two-dimensional random walk and reports the resulting displacement path.",
    ),
    "dataframe" => Benchmark(
        "DataFrame processing",
        "What does a DataFrame cost compared with a loop?",
        "Groups rows and computes aggregate statistics with DataFrames.jl and with a hand-written loop.",
    ),
)

rounded(x; digits = 6) = round(Float64(x); digits = digits)

const SAMPLE_BUDGET_SECONDS = Ref(0.5)   # per variant; warmup and tests lower it
const MIN_SAMPLES = 3
const MAX_SAMPLES = 60

"""
    measure(work; budget, max_samples)

Run `work` repeatedly for about `budget` seconds. Returns the last value, the
sample times in milliseconds and the bytes allocated by one run. The first run is
discarded: it pays for cold caches.
"""
function measure(work; budget = SAMPLE_BUDGET_SECONDS[], max_samples = MAX_SAMPLES)
    value = work()
    samples = Float64[]
    bytes = 0
    started = time()
    while length(samples) < MIN_SAMPLES || (time() - started < budget && length(samples) < max_samples)
        timed = @timed work()
        value, bytes = timed.value, timed.bytes
        push!(samples, timed.time * 1000)
    end
    return value, samples, bytes
end

function variant(name::String, samples::Vector{Float64}, bytes::Integer)
    return Dict{String, Any}(
        "name" => name,
        "median_ms" => rounded(median(samples); digits = 4),
        "min_ms" => rounded(minimum(samples); digits = 4),
        "q1_ms" => rounded(quantile(samples, 0.25); digits = 4),
        "q3_ms" => rounded(quantile(samples, 0.75); digits = 4),
        "allocated_bytes" => Int(bytes),
        "samples_ms" => rounded.(samples; digits = 4),
    )
end

"Time each named piece of work and return the first value with all variants."
function compare(works::Pair{String}...)
    variants = Dict{String, Any}[]
    first_value = nothing
    for (index, (name, work)) in enumerate(works)
        value, samples, bytes = measure(work)
        index == 1 && (first_value = value)
        push!(variants, variant(name, samples, bytes))
    end
    return first_value, variants
end

times_faster(ratio) = ratio >= 10 ? string(round(Int, ratio)) : string(round(ratio; digits = 1))

"One sentence with the outcome. Refuses to name a winner when the spreads overlap."
function verdict(variants)
    ranked = sort(variants; by = v -> v["median_ms"])
    fastest, slowest = first(ranked), last(ranked)
    ratio = slowest["median_ms"] / max(fastest["median_ms"], 1e-6)
    if ratio < 1.1 || fastest["q3_ms"] >= slowest["q1_ms"]
        return "Too close to call: the timings overlap."
    end
    return "$(fastest["name"]) ran $(times_faster(ratio)) times faster than $(lowercasefirst(slowest["name"]))."
end

function benchmark_result(name::String; input, result, chart, variants)
    return Dict{String, Any}(
        "benchmark" => name,
        "title" => BENCHMARKS[name].title,
        "question" => BENCHMARKS[name].question,
        "explanation" => BENCHMARKS[name].explanation,
        "verdict" => verdict(variants),
        "input" => input,
        "duration_ms" => rounded(variants[1]["median_ms"]; digits = 3),
        "variants" => variants,
        "result" => result,
        "chart" => chart,
    )
end

# --- Matrix multiplication ---------------------------------------------------

# Julia stores matrices by column, so walking down a column reads memory in order.
function multiply_by_columns(A, B)
    n = size(A, 1)
    C = zeros(n, n)
    @inbounds for j in 1:n, k in 1:n
        b = B[k, j]
        @simd for i in 1:n
            C[i, j] += A[i, k] * b
        end
    end
    return C
end

function multiply_by_rows(A, B)
    n = size(A, 1)
    C = zeros(n, n)
    @inbounds for i in 1:n, k in 1:n
        a = A[i, k]
        for j in 1:n
            C[i, j] += a * B[k, j]
        end
    end
    return C
end

function run_matrix(n::Int)
    A = rand(Float64, n, n)
    B = rand(Float64, n, n)
    C, variants = compare(
        "OpenBLAS" => () -> A * B,
        "Loops in column order" => () -> multiply_by_columns(A, B),
        "Loops in row order" => () -> multiply_by_rows(A, B),
    )
    return benchmark_result("matrix";
        input = Dict("n" => n),
        result = Dict(
            "checksum" => rounded(sum(@view C[1:min(n, 10), 1:min(n, 10)])),
            "matrix_shape" => "$(n)x$(n)",
            "operations_estimate" => 2 * n^3,
        ),
        chart = Dict("labels" => [v["name"] for v in variants], "data" => [v["median_ms"] for v in variants]),
        variants,
    )
end

# --- Monte Carlo pi ----------------------------------------------------------

function count_inside(samples::Int)
    inside = 0
    for _ in 1:samples
        x, y = rand(), rand()
        inside += (x * x + y * y <= 1.0)
    end
    return inside
end

count_inside_vectorised(samples::Int) = sum(rand(samples) .^ 2 .+ rand(samples) .^ 2 .<= 1.0)

function run_monte_carlo_pi(samples::Int)
    _, variants = compare(
        "Plain loop" => () -> count_inside(samples),
        "Vectorised arrays" => () -> count_inside_vectorised(samples),
    )
    # A separate run records how the estimate converges, outside the timings.
    checkpoints = unique(round.(Int, range(max(100, samples ÷ 20), samples; length = 20)))
    convergence = Float64[]
    inside, seen = 0, 0
    for checkpoint in checkpoints
        inside += count_inside(checkpoint - seen)
        seen = checkpoint
        push!(convergence, rounded(4 * inside / seen))
    end
    estimate = 4 * inside / samples
    return benchmark_result("monte-carlo-pi";
        input = Dict("samples" => samples),
        result = Dict("pi_estimate" => rounded(estimate), "absolute_error" => rounded(abs(pi - estimate))),
        chart = Dict("labels" => checkpoints, "data" => convergence),
        variants,
    )
end

# --- Heat diffusion ----------------------------------------------------------

function initial_heat(grid::Int)
    field = zeros(Float64, grid, grid)
    field[:, 1] .= 1.0
    field[1, :] .= 0.75
    return field
end

@inline stencil(f, i, j) = @inbounds 0.25 * (f[i - 1, j] + f[i + 1, j] + f[i, j - 1] + f[i, j + 1])

function diffuse_by_columns(grid::Int, steps::Int)
    field = initial_heat(grid)
    next_field = copy(field)
    for _ in 1:steps
        for j in 2:grid-1, i in 2:grid-1
            @inbounds next_field[i, j] = stencil(field, i, j)
        end
        field, next_field = next_field, field
    end
    return field
end

function diffuse_by_rows(grid::Int, steps::Int)
    field = initial_heat(grid)
    next_field = copy(field)
    for _ in 1:steps
        for i in 2:grid-1, j in 2:grid-1
            @inbounds next_field[i, j] = stencil(field, i, j)
        end
        field, next_field = next_field, field
    end
    return field
end

function run_heat_diffusion(grid::Int, steps::Int)
    field, variants = compare(
        "Column order" => () -> diffuse_by_columns(grid, steps),
        "Row order" => () -> diffuse_by_rows(grid, steps),
    )
    return benchmark_result("heat-diffusion";
        input = Dict("grid" => grid, "steps" => steps),
        result = Dict("average_temperature" => rounded(mean(field)), "max_temperature" => rounded(maximum(field))),
        chart = Dict("heatmap" => [[rounded(field[i, j]; digits = 4) for j in 1:grid] for i in 1:grid]),
        variants,
    )
end

# --- Random walk -------------------------------------------------------------

function walk_with_branches(steps::Int)
    x = y = 0
    for _ in 1:steps
        direction = rand(1:4)
        if direction == 1
            x += 1
        elseif direction == 2
            x -= 1
        elseif direction == 3
            y += 1
        else
            y -= 1
        end
    end
    return x, y
end

const STEP_X = (1, -1, 0, 0)
const STEP_Y = (0, 0, 1, -1)

function walk_with_table(steps::Int)
    x = y = 0
    for _ in 1:steps
        direction = rand(1:4)
        @inbounds x += STEP_X[direction]
        @inbounds y += STEP_Y[direction]
    end
    return x, y
end

function run_random_walk(steps::Int)
    _, variants = compare(
        "Lookup table" => () -> walk_with_table(steps),
        "If and else" => () -> walk_with_branches(steps),
    )
    # The plotted path is a separate walk, sampled at no more than ~500 points.
    sample_every = max(1, steps ÷ 500)
    x = y = 0
    xs, ys = Int[0], Int[0]
    done = 0
    while done < steps
        chunk = min(sample_every, steps - done)
        dx, dy = walk_with_table(chunk)
        x += dx
        y += dy
        done += chunk
        push!(xs, x)
        push!(ys, y)
    end
    return benchmark_result("random-walk";
        input = Dict("steps" => steps),
        result = Dict("final_x" => x, "final_y" => y, "distance_from_origin" => rounded(sqrt(x^2 + y^2))),
        chart = Dict("x" => xs, "y" => ys),
        variants,
    )
end

# --- DataFrame ---------------------------------------------------------------

const GROUPS = 20

function aggregate_dataframe(df::DataFrame)
    return combine(groupby(df, :group),
        :value => mean => :value_mean,
        :value => sum => :value_sum,
        :weight => mean => :weight_mean,
        nrow => :rows,
    )
end

function aggregate_loop(group::Vector{Int}, value::Vector{Float64}, weight::Vector{Float64})
    value_sum = zeros(GROUPS)
    weight_sum = zeros(GROUPS)
    rows = zeros(Int, GROUPS)
    @inbounds for i in eachindex(group, value, weight)
        g = group[i]
        value_sum[g] += value[i]
        weight_sum[g] += weight[i]
        rows[g] += 1
    end
    return value_sum, value_sum ./ rows, weight_sum ./ rows, rows
end

function run_dataframe(rows::Int)
    group, value, weight = rand(1:GROUPS, rows), rand(rows), rand(rows) .+ 0.1
    df = DataFrame(; group, value, weight, copycols = false)
    grouped, variants = compare(
        "DataFrames.jl" => () -> aggregate_dataframe(df),
        "Plain loop" => () -> aggregate_loop(group, value, weight),
    )
    top_group = grouped[argmax(grouped.value_sum), :]
    return benchmark_result("dataframe";
        input = Dict("rows" => rows),
        result = Dict(
            "groups" => nrow(grouped),
            "top_group" => Int(top_group.group),
            "top_group_sum" => rounded(top_group.value_sum),
        ),
        chart = Dict(
            "labels" => string.(grouped.group),
            "data" => [rounded(v; digits = 4) for v in grouped.value_mean],
        ),
        variants,
    )
end
