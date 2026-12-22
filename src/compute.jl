using CodecZlib

# Serves pictures and simulations: strict parameters in, cached bytes out.

# --- Parameters --------------------------------------------------------------

# Unknown keys are rejected, so junk parameters cannot be used to dodge caches.
function check_keys(query, allowed)
    for key in keys(query)
        key in allowed || throw(ArgumentError("Unknown parameter: $(first(key, 40))"))
    end
end

function float_param(query, key::String, default::Float64, lo::Float64, hi::Float64)
    haskey(query, key) || return default
    value = tryparse(Float64, query[key])
    (value !== nothing && isfinite(value)) || throw(ArgumentError("$key must be a number"))
    lo <= value <= hi || throw(ArgumentError("$key must be between $lo and $hi"))
    return value + 0.0   # turns -0.0 into 0.0
end

function int_param(query, key::String, default::Int, lo::Int, hi::Int)
    haskey(query, key) || return default
    value = tryparse(Int, query[key])
    value === nothing && throw(ArgumentError("$key must be a whole number"))
    lo <= value <= hi || throw(ArgumentError("$key must be between $lo and $hi"))
    return value
end

function palette_param(query)
    name = get(query, "p", DEFAULT_PALETTE)
    haskey(PALETTES, name) || throw(ArgumentError("p must be one of: $(join(sort!(collect(keys(PALETTES))), ", "))"))
    return name
end

const JULIA_KEYS = ("cr", "ci", "x", "y", "z")

julia_params(query) = (
    cr = float_param(query, "cr", 0.36, -2.5, 2.5),
    ci = float_param(query, "ci", 0.36, -2.5, 2.5),
    x = float_param(query, "x", 0.0, -2.0, 2.0),
    y = float_param(query, "y", 0.0, -2.0, 2.0),
    z = float_param(query, "z", 1.0, 0.5, 1.0e11),
)

reaction_params(query) = (
    f = float_param(query, "f", 0.0545, REACTION_BOUNDS.f...),
    k = float_param(query, "k", 0.062, REACTION_BOUNDS.k...),
    seed = int_param(query, "seed", 1, 1, 9999),
)

pendulum_params(query) = (
    a1 = float_param(query, "a1", 2.0, -Float64(pi), Float64(pi)),
    a2 = float_param(query, "a2", 2.5, -Float64(pi), Float64(pi)),
)

# The painted grid travels in the URL: two bits per cell, base64url, row by row.
const HEAT_CELLS_LENGTH = HEAT_PAINT^2 * 2 ÷ 6
const BASE64URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
const BASE64URL_VALUES = Dict(ch => UInt8(i - 1) for (i, ch) in enumerate(BASE64URL))

function decode_cells(text::AbstractString)
    length(text) == HEAT_CELLS_LENGTH || throw(ArgumentError("cells must be $HEAT_CELLS_LENGTH characters"))
    paint = Matrix{HeatCell}(undef, HEAT_PAINT, HEAT_PAINT)
    index = 0
    for ch in text
        value = get(BASE64URL_VALUES, ch, nothing)
        value === nothing && throw(ArgumentError("cells contains an invalid character"))
        for shift in (4, 2, 0)
            index += 1
            paint[index] = HeatCell((value >> shift) & 0x03)
        end
    end
    return paint
end

function encode_cells(paint::Matrix{HeatCell})
    return join(BASE64URL[1 + (Int(paint[i]) << 4 | Int(paint[i + 1]) << 2 | Int(paint[i + 2]))] for i in 1:3:length(paint))
end

# Two sources and a wall with a gap: something worth watching before you draw.
function default_paint()
    paint = fill(EMPTY, HEAT_PAINT, HEAT_PAINT)
    paint[7:13, 9:15] .= HOT
    paint[35:41, 33:39] .= COLD
    paint[24:25, 1:19] .= WALL
    paint[24:25, 27:48] .= WALL
    return paint
end
const DEFAULT_CELLS = encode_cells(default_paint())

heat_params(query) = (
    cells = String(get(query, "cells", DEFAULT_CELLS)),
    hold = int_param(query, "hold", 1, 0, 1) == 1,
)

# --- Bounded work and caching ------------------------------------------------

struct OverloadedError <: Exception end

struct Computed
    body::Vector{UInt8}
    content_type::String
    gzipped::Bool
    compute_ms::Float64
end

# One render at a time. It runs on the default thread pool, so the interactive
# thread that serves HTTP stays free. A short queue absorbs bursts.
const RENDER_SLOT = Base.Semaphore(1)
const RENDER_WAITING = Threads.Atomic{Int}(0)
const MAX_RENDER_WAITING = 32

const CACHE_LIMIT_BYTES = 24 * 1024 * 1024
const CACHE = Dict{Any, Computed}()
const CACHE_ORDER = Any[]
const CACHE_BYTES = Ref(0)
const CACHE_LOCK = ReentrantLock()

cached(key) = lock(() -> get(CACHE, key, nothing), CACHE_LOCK)

function remember!(key, value::Computed)
    lock(CACHE_LOCK) do
        haskey(CACHE, key) && return
        CACHE[key] = value
        push!(CACHE_ORDER, key)
        CACHE_BYTES[] += length(value.body)
        while CACHE_BYTES[] > CACHE_LIMIT_BYTES
            CACHE_BYTES[] -= length(pop!(CACHE, popfirst!(CACHE_ORDER)).body)
        end
    end
    return value
end

"Return the cached result for `key`, or run `work` within the render limits."
function compute(work, key, content_type::String; gzip::Bool = false)
    hit = cached(key)
    hit === nothing || return hit
    if Threads.atomic_add!(RENDER_WAITING, 1) >= MAX_RENDER_WAITING
        Threads.atomic_sub!(RENDER_WAITING, 1)
        throw(OverloadedError())
    end
    try
        Base.acquire(RENDER_SLOT) do
            # Another request may have finished the same work while this one waited.
            hit = cached(key)
            hit === nothing || return hit
            task = Threads.@spawn :default begin
                timed = @timed work()
                body = gzip ? transcode(GzipCompressor(level = 5), timed.value) : timed.value
                Computed(body, content_type, gzip, timed.time * 1000)
            end
            return remember!(key, fetch(task))
        end
    finally
        Threads.atomic_sub!(RENDER_WAITING, 1)
    end
end

function computed_response(req::HTTP.Request, result::Computed)
    headers = [
        "Content-Type" => result.content_type,
        "Cache-Control" => "public, max-age=86400",
        # Same-origin scripts read this to show how long Julia took.
        "Server-Timing" => "compute;dur=$(round(result.compute_ms; digits = 1))",
    ]
    body = result.body
    if result.gzipped
        push!(headers, "Vary" => "Accept-Encoding")
        if occursin("gzip", HTTP.header(req, "Accept-Encoding", ""))
            push!(headers, "Content-Encoding" => "gzip")
        else
            body = transcode(GzipDecompressor, body)
        end
    end
    return HTTP.Response(200, headers, body)
end

"Length-prefixed JSON, padded to 4 bytes, followed by raw data."
function pack(meta, data::AbstractArray)
    header = JSON3.write(meta)
    header *= " "^mod(-ncodeunits(header), 4)
    io = IOBuffer()
    write(io, htol(UInt32(ncodeunits(header))), header, data)
    return take!(io)
end

# --- Pictures ----------------------------------------------------------------

const MAX_PIXELS = 2_400_000
const MAX_PIXEL_ITERATIONS = 1.2e9

"Shrink the picture, keeping its shape, until the worst case fits the work limit."
function fit_view(x, y, zoom, width::Int, height::Int)
    budget = min(MAX_PIXELS, MAX_PIXEL_ITERATIONS / iteration_budget(View(x, y, zoom, width, height)))
    scale = min(1.0, sqrt(budget / (width * height)))
    return View(x, y, zoom, floor(Int, width * scale), floor(Int, height * scale))
end

function size_params(query, width, height)
    return int_param(query, "w", width, 64, 2400), int_param(query, "h", height, 64, 2400)
end

function render_julia_png(req, query)
    check_keys(query, (JULIA_KEYS..., "w", "h", "p"))
    c, palette = julia_params(query), palette_param(query)
    view = fit_view(c.x, c.y, c.z, size_params(query, 1600, 1000)...)
    return compute(("julia", c.cr, c.ci, view, palette), "image/png") do
        encode_png(render_julia(c.cr, c.ci, view), PALETTE_COLORS[palette])
    end
end

function render_mandelbrot_png(req, query)
    check_keys(query, ("p",))
    palette = palette_param(query)
    return compute(("mandelbrot", palette), "image/png") do
        encode_png(render_mandelbrot(STATIC_MAP_SIZE), PALETTE_COLORS[palette])
    end
end

const STATIC_MAPS = ("double-pendulum", "reaction-diffusion")

function load_map(name::String)
    pixels = transcode(GzipDecompressor, read(joinpath(MAPS_DIR, "$name.bin.gz")))
    return reshape(pixels, STATIC_MAP_SIZE, STATIC_MAP_SIZE)
end

function render_map_png(name::String)
    return function (req, query)
        check_keys(query, ("p",))
        palette = palette_param(query)
        return compute(("map", name, palette), "image/png") do
            encode_png(load_map(name), PALETTE_COLORS[palette])
        end
    end
end

# Stills for social previews and links between pages.
const STILL_WIDTH, STILL_HEIGHT = 1200, 630

"Bilinear enlargement that covers the still, cropping the overflow."
function enlarge(pixels::AbstractMatrix{UInt8}, width::Int, height::Int)
    n, m = size(pixels)
    scale = min(n / width, m / height)
    out = Matrix{UInt8}(undef, width, height)
    for y in 1:height, x in 1:width
        fx = clamp((n + 1) / 2 + (x - (width + 1) / 2) * scale, 1, n)
        fy = clamp((m + 1) / 2 + (y - (height + 1) / 2) * scale, 1, m)
        x0, y0 = floor(Int, fx), floor(Int, fy)
        x1, y1 = min(x0 + 1, n), min(y0 + 1, m)
        dx, dy = fx - x0, fy - y0
        top = (1 - dx) * pixels[x0, y0] + dx * pixels[x1, y0]
        bottom = (1 - dx) * pixels[x0, y1] + dx * pixels[x1, y1]
        out[x, y] = round(UInt8, (1 - dy) * top + dy * bottom)
    end
    return out
end

"The whole square plate, centred on the page ground, with sharp walls."
function draw_plate(frame::Matrix{UInt8}, width::Int, height::Int)
    n = size(frame, 1)
    # Walls are index 0. Blending that with temperatures would invent colours, so
    # wall cells borrow a neighbour's temperature and are drawn on top afterwards.
    filled = copy(frame)
    for j in 1:n, i in 1:n
        frame[i, j] == 0x00 || continue
        for (a, b) in ((i - 1, j), (i + 1, j), (i, j - 1), (i, j + 1))
            if checkbounds(Bool, frame, a, b) && frame[a, b] != 0x00
                filled[i, j] = frame[a, b]
                break
            end
        end
        filled[i, j] == 0x00 && (filled[i, j] = 0x80)
    end
    plate = enlarge(filled, height, height)
    for y in 1:height, x in 1:height
        frame[cld(x * n, height), cld(y * n, height)] == 0x00 && (plate[x, y] = 0x00)
    end
    out = fill(0x80, width, height)
    left = (width - height) ÷ 2
    out[left+1:left+height, :] .= plate
    return out
end

function heat_still(req, query)
    check_keys(query, ("cells", "hold", "p"))
    params, palette = heat_params(query), palette_param(query)
    paint = decode_cells(params.cells)
    return compute(("heat-still", params, palette), "image/png") do
        frame = simulate_heat(paint, params.hold)[:, :, HEAT_FRAMES * 2 ÷ 3]
        encode_png(draw_plate(frame, STILL_WIDTH, STILL_HEIGHT), HEAT_COLORS[palette])
    end
end

function reaction_still(req, query)
    check_keys(query, ("f", "k", "seed", "p"))
    params, palette = reaction_params(query), palette_param(query)
    return compute(("reaction-still", params, palette), "image/png") do
        frame = max.(simulate_reaction(params.f, params.k, params.seed)[:, :, end], 0x01)
        encode_png(enlarge(frame, STILL_WIDTH, STILL_HEIGHT), PALETTE_COLORS[palette])
    end
end

"Path of the lower bob for every pendulum; later pendulums use later colours."
function draw_pendulums(angles::Array{Float32, 3}, width::Int, height::Int)
    pixels = fill(0x01, width, height)
    scale = 0.23 * height
    count, frames = size(angles, 2), min(size(angles, 3), 7 * PENDULUM_FPS)
    for p in count:-1:1
        shade = round(UInt8, 120 + 100 * (p - 1) / (count - 1))
        for frame in 1:frames-1, s in 0:0.04:0.96
            a1 = (1 - s) * angles[1, p, frame] + s * angles[1, p, frame + 1]
            a2 = (1 - s) * angles[2, p, frame] + s * angles[2, p, frame + 1]
            x = round(Int, width / 2 + scale * (sin(a1) + sin(a2)))
            y = round(Int, height / 2 + scale * (cos(a1) + cos(a2)))
            for dy in 0:1, dx in 0:1
                checkbounds(Bool, pixels, x + dx, y + dy) && (pixels[x + dx, y + dy] = shade)
            end
        end
    end
    return pixels
end

function pendulum_still(req, query)
    check_keys(query, ("a1", "a2", "p"))
    params, palette = pendulum_params(query), palette_param(query)
    return compute(("pendulum-still", params, palette), "image/png") do
        angles, _ = simulate_pendulums(params.a1, params.a2)
        encode_png(draw_pendulums(angles, STILL_WIDTH, STILL_HEIGHT), PALETTE_COLORS[palette])
    end
end

# --- Simulations -------------------------------------------------------------

const BINARY = "application/octet-stream"

function heat_simulation(req, query)
    check_keys(query, ("cells", "hold"))
    params = heat_params(query)
    paint = decode_cells(params.cells)
    return compute(("heat", params), BINARY; gzip = true) do
        frames = simulate_heat(paint, params.hold)
        pack(Dict("size" => HEAT_GRID, "frames" => HEAT_FRAMES, "steps" => HEAT_STEPS), frames)
    end
end

function reaction_simulation(req, query)
    check_keys(query, ("f", "k", "seed"))
    params = reaction_params(query)
    return compute(("reaction", params), BINARY; gzip = true) do
        frames = simulate_reaction(params.f, params.k, params.seed)
        pack(Dict("size" => REACTION_GRID, "frames" => REACTION_FRAMES, "steps" => REACTION_STEPS), frames)
    end
end

function pendulum_simulation(req, query)
    check_keys(query, ("a1", "a2"))
    params = pendulum_params(query)
    return compute(("pendulum", params), BINARY; gzip = true) do
        angles, energy_error = simulate_pendulums(params.a1, params.a2)
        pack(Dict(
            "count" => PENDULUM_COUNT,
            "frames" => size(angles, 3),
            "fps" => PENDULUM_FPS,
            "spread" => PENDULUM_SPREAD,
            "energy_error" => energy_error,
        ), angles)
    end
end

const COMPUTE_ROUTES = Dict{String, Function}(
    "/render/julia.png" => render_julia_png,
    "/render/mandelbrot.png" => render_mandelbrot_png,
    "/render/double-pendulum-map.png" => render_map_png("double-pendulum"),
    "/render/reaction-diffusion-map.png" => render_map_png("reaction-diffusion"),
    "/render/heat.png" => heat_still,
    "/render/reaction-diffusion.png" => reaction_still,
    "/render/double-pendulum.png" => pendulum_still,
    "/sim/heat" => heat_simulation,
    "/sim/reaction-diffusion" => reaction_simulation,
    "/sim/double-pendulum" => pendulum_simulation,
)

function compute_response(req::HTTP.Request, uri)
    try
        return computed_response(req, COMPUTE_ROUTES[uri.path](req, HTTP.queryparams(uri)))
    catch err
        if err isa ArgumentError
            return json_response(Dict("error" => err.msg); status = 400)
        elseif err isa OverloadedError
            response = json_response(Dict("error" => "The server is busy. Try again in a moment."); status = 503)
            HTTP.setheader(response, "Retry-After" => "2")
            return response
        end
        rethrow()
    end
end
