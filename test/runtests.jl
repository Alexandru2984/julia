include("helpers.jl")

# Each part is independent, so they can run as separate processes:
#   julia --project=. test/runtests.jl unit storage
# With no arguments (and under Pkg.test) every part runs.
const PARTS = ["unit", "storage", "http", "server", "render", "simulations", "postgres"]
selected = isempty(ARGS) ? PARTS : ARGS
issubset(selected, PARTS) || error("Unknown test part; choose from: $(join(PARTS, ", "))")

@testset "JuliaScientificBenchmarkLab" begin
    for part in selected
        @testset "$part" begin
            include("$part.jl")
        end
    end
end
