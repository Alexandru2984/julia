# Regenerates the two parameter maps that are too slow to compute per request:
#   julia -t 4 --project=. scripts/build_maps.jl
# The output is raw palette indices, so the server can colour them for any theme.
using CodecZlib, JuliaScientificBenchmarkLab
const Lab = JuliaScientificBenchmarkLab
const SIZE = Lab.STATIC_MAP_SIZE

# Double pendulum: x is θ1, y is θ2 (up is positive), both from -π to π.
function pendulum_map()
    pixels = zeros(UInt8, SIZE, SIZE)
    angle(p) = -pi + 2pi * (p - 0.5) / SIZE
    limit = 25.0
    Threads.@threads :dynamic for y in 1:cld(SIZE, 2)
        for x in 1:SIZE
            t = Lab.flip_time(angle(x), -angle(y), limit)
            shade = isfinite(t) ? round(UInt8, 255 - 190 * clamp(log(t / 0.4) / log(limit / 0.4), 0, 1)) : 0x01
            pixels[x, y] = shade
            pixels[SIZE - x + 1, SIZE - y + 1] = shade   # mirror symmetry
        end
    end
    return pixels
end

# Gray-Scott: x is the kill rate, y is the feed rate (up is larger).
function reaction_map()
    # The solver wraps around, so simulate a margin and crop it: otherwise the
    # opposite end of the map leaks in along every edge.
    margin = 32
    n = SIZE + 2 * margin
    u, v = Lab.seed_reaction(n, 7, 1_100)
    u2, v2 = copy(u), copy(v)
    (k0, k1), (f0, f1) = Lab.REACTION_BOUNDS.k, Lab.REACTION_BOUNDS.f
    kill = Float32[k0 + (k1 - k0) * clamp((i - 1.5 - margin) / SIZE, 0, 1) for i in 1:n+2, _ in 1:n+2]
    feed = Float32[f1 - (f1 - f0) * clamp((j - 1.5 - margin) / SIZE, 0, 1) for _ in 1:n+2, j in 1:n+2]
    for _ in 1:14_000
        Lab.reaction_step!(u2, v2, u, v, feed, kill)
        u, u2, v, v2 = u2, u, v2, v
    end
    return [Lab.concentration_index(v[i + 1, j + 1]) for i in margin+1:margin+SIZE, j in margin+1:margin+SIZE]
end

mkpath(Lab.MAPS_DIR)
for (name, build) in ("double-pendulum" => pendulum_map, "reaction-diffusion" => reaction_map)
    isempty(ARGS) || name in ARGS || continue
    elapsed = @elapsed pixels = build()
    write(joinpath(Lab.MAPS_DIR, "$name.bin.gz"), transcode(GzipCompressor(level = 9), vec(pixels)))
    println("$name: $(round(elapsed; digits = 1)) s")
end
