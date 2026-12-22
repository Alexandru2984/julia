module JuliaScientificBenchmarkLab

include("storage.jl")
include("validation.jl")
include("benchmarks.jl")
include("png.jl")
include("palettes.jl")
include("fractals.jl")
include("simulations.jl")
include("routes.jl")
include("compute.jl")
include("pages.jl")
include("warmup.jl")

export main

# Nginx already limits all of this. The app keeps its own bounds so that it stays
# safe if the proxy configuration ever changes.
start_server(port) = HTTP.serve!(
    app, "127.0.0.1", port;
    read_timeout = 10, write_timeout = 30, idle_timeout = 60,
    max_header_bytes = 32 * 1024, max_body_bytes = MAX_BODY_BYTES,
    allow_h2c = false,
)

function main()
    # The service runs under a CPU quota smaller than the host's core count.
    # OpenBLAS sizes its pool from the host, so its threads get throttled
    # mid-multiplication: a 240x240 product had a 47.8 ms median with 5 BLAS
    # threads and 1.9 ms with one, both under CPUQuota=150%.
    BLAS.set_num_threads(1)
    init_storage!()
    site()   # fail now, not on the first visit, if a page or asset is missing

    host = get(ENV, "APP_HOST", "127.0.0.1")
    host == "127.0.0.1" || error("APP_HOST must be 127.0.0.1")
    port = parse(Int, get(ENV, "APP_PORT", "8095"))

    @info "Starting Julia Scientific Benchmark Lab" host = host port = port
    wait(start_server(port))
end

end
