using PrecompileTools

"Run every benchmark, render and simulation once at a small size."
function warmup!()
    budget = SAMPLE_BUDGET_SECONDS[]
    SAMPLE_BUDGET_SECONDS[] = 0.0
    try
        JSON3.write(run_matrix(10))
        JSON3.write(run_monte_carlo_pi(1_000))
        JSON3.write(run_heat_diffusion(10, 1))
        JSON3.write(run_random_walk(10))
        JSON3.write(run_dataframe(1_000))
    finally
        SAMPLE_BUDGET_SECONDS[] = budget
    end
    for path in sort!(collect(keys(COMPUTE_ROUTES)))
        query = path == "/render/julia.png" ? "?w=64&h=64" : ""
        response = app(HTTP.Request("GET", path * query))
        response.status == 200 || error("Warmup failed for $path with status $(response.status)")
    end
    foreach(path -> app(HTTP.Request("GET", path)), [NAV_ORDER; "/sitemap.xml"; "/nope"])
    SITE[] = nothing
    return nothing
end

# Compile these paths into the package image, so a restart serves requests at once.
# Storage is left out on purpose: precompilation must never open a database.
@compile_workload begin
    warmup!()
    lock(CACHE_LOCK) do
        empty!(CACHE)
        empty!(CACHE_ORDER)
        CACHE_BYTES[] = 0
    end
end
