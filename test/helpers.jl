using Test
using HTTP
using JSON3
using JuliaScientificBenchmarkLab

const JSBL = JuliaScientificBenchmarkLab
JSBL.SAMPLE_BUDGET_SECONDS[] = 0.02   # enough samples to test, without the wait

# A stand-in connection for exercising the pool mechanics without a database.
mutable struct FakeConn
    id::Int
    alive::Bool
end

# Run `f` against a throwaway SQLite database in a temp dir. DATABASE_URL is
# forced unset so storage tests never touch a real Postgres (prod) instance,
# and JULIA_BENCH_DATA_DIR redirects the SQLite file away from ./data.
function with_fresh_db(f)
    mktempdir() do dir
        withenv("JULIA_BENCH_DATA_DIR" => dir, "DATABASE_URL" => nothing) do
            JSBL.init_storage!()
            f()
        end
    end
end
