# Deterministic simulations. Each one is a pure function of its parameters, so a
# URL fully describes a result and responses can be cached.

const STATIC_MAP_SIZE = 512
const MAPS_DIR = joinpath(dirname(@__DIR__), "maps")

# --- Heat ------------------------------------------------------------------
# The visitor paints a coarse grid; every painted cell covers 2x2 solver cells.

const HEAT_PAINT = 48
const HEAT_GRID = 2 * HEAT_PAINT
const HEAT_FRAMES = 72
const HEAT_STEPS = 9_000
@enum HeatCell::UInt8 EMPTY = 0 HOT = 1 COLD = 2 WALL = 3

# 0 is reserved for walls, 128 is the ambient temperature.
temperature_byte(t::Float32) = unsafe_trunc(UInt8, clamp(round(128f0 + 127f0 * t), 1f0, 255f0))

"""
    simulate_heat(paint, hold)

Explicit finite differences for the heat equation with insulated walls and
borders. With `hold`, painted cells keep their temperature; otherwise they are
only the starting condition. Returns `HEAT_GRID × HEAT_GRID × HEAT_FRAMES` bytes.
"""
function simulate_heat(paint::Matrix{HeatCell}, hold::Bool)
    n = HEAT_GRID
    alpha = 0.24f0
    # One ghost cell on each side. Ghosts stay closed, which insulates the border.
    field = zeros(Float32, n + 2, n + 2)
    open_cell = zeros(Float32, n + 2, n + 2)
    source = zeros(Float32, n + 2, n + 2)
    free = ones(Float32, n + 2, n + 2)
    for j in 1:n, i in 1:n
        cell = paint[cld(i, 2), cld(j, 2)]
        open_cell[i + 1, j + 1] = cell == WALL ? 0f0 : 1f0
        if cell == HOT || cell == COLD
            value = cell == HOT ? 1f0 : -1f0
            field[i + 1, j + 1] = value
            if hold
                source[i + 1, j + 1] = value
                free[i + 1, j + 1] = 0f0
            end
        end
    end
    next = copy(field)
    frames = Array{UInt8}(undef, n, n, HEAT_FRAMES)
    step = 0
    for frame in 1:HEAT_FRAMES
        # Diffusion slows down as it spreads, so later frames cover more time.
        target = round(Int, HEAT_STEPS * ((frame - 1) / (HEAT_FRAMES - 1))^2.2)
        while step < target
            heat_step!(next, field, open_cell, source, free, alpha)
            field, next = next, field
            step += 1
        end
        @inbounds for j in 1:n, i in 1:n
            frames[i, j, frame] = open_cell[i + 1, j + 1] == 0f0 ? 0x00 : temperature_byte(field[i + 1, j + 1])
        end
    end
    return frames
end

function heat_step!(next, field, open_cell, source, free, alpha)
    n = size(field, 1)
    @inbounds for j in 2:n-1
        @simd ivdep for i in 2:n-1
            t = field[i, j]
            flux = open_cell[i - 1, j] * (field[i - 1, j] - t) +
                   open_cell[i + 1, j] * (field[i + 1, j] - t) +
                   open_cell[i, j - 1] * (field[i, j - 1] - t) +
                   open_cell[i, j + 1] * (field[i, j + 1] - t)
            next[i, j] = source[i, j] + free[i, j] * (t + alpha * open_cell[i, j] * flux)
        end
    end
    return nothing
end

# --- Gray-Scott reaction-diffusion -----------------------------------------

const REACTION_GRID = 128
const REACTION_FRAMES = 60
const REACTION_STEPS = 12_000
const REACTION_BOUNDS = (k = (0.040, 0.070), f = (0.010, 0.080))

function wrap_edges!(a)
    n, m = size(a)
    @inbounds for j in 1:m
        a[1, j] = a[n - 1, j]
        a[n, j] = a[2, j]
    end
    @inbounds for i in 1:n
        a[i, 1] = a[i, m - 1]
        a[i, m] = a[i, 2]
    end
    return nothing
end

# `feed` and `kill` are indexed per cell (map) or are scalars (single simulation).
@inline at(x::Float32, i, j) = x
Base.@propagate_inbounds at(x::Matrix{Float32}, i, j) = x[i, j]

function reaction_step!(u2, v2, u, v, feed, kill)
    n, m = size(u)
    wrap_edges!(u)
    wrap_edges!(v)
    @inbounds for j in 2:m-1
        @simd ivdep for i in 2:n-1
            uc, vc = u[i, j], v[i, j]
            f, k = at(feed, i, j), at(kill, i, j)
            reaction = uc * vc * vc
            lap_u = u[i - 1, j] + u[i + 1, j] + u[i, j - 1] + u[i, j + 1] - 4f0 * uc
            lap_v = v[i - 1, j] + v[i + 1, j] + v[i, j - 1] + v[i, j + 1] - 4f0 * vc
            u2[i, j] = uc + 0.20f0 * lap_u - reaction + f * (1f0 - uc)
            v2[i, j] = vc + 0.10f0 * lap_v + reaction - (f + k) * vc
        end
    end
    return nothing
end

function seed_reaction(n::Int, seed::Int, spots::Int)
    rng = Xoshiro(seed)
    u = ones(Float32, n + 2, n + 2)
    v = zeros(Float32, n + 2, n + 2)
    for _ in 1:spots
        ci, cj = rand(rng, 1:n), rand(rng, 1:n)
        for dj in -4:4, di in -4:4
            i, j = mod1(ci + di, n) + 1, mod1(cj + dj, n) + 1
            u[i, j] = 0.50f0 + 0.04f0 * rand(rng, Float32)
            v[i, j] = 0.25f0 + 0.04f0 * rand(rng, Float32)
        end
    end
    return u, v
end

# 64 levels: invisible after interpolation, and it halves the compressed size.
concentration_byte(v::Float32) = unsafe_trunc(UInt8, clamp(v / 0.42f0, 0f0, 1f0) * 63f0) << 2

# Palette index for still pictures: empty dish is the page ground, not "inside".
concentration_index(v::Float32) = unsafe_trunc(UInt8, 1f0 + 254f0 * clamp(v / 0.42f0, 0f0, 1f0))

function simulate_reaction(feed::Float64, kill::Float64, seed::Int)
    n = REACTION_GRID
    u, v = seed_reaction(n, seed, 9)
    u2, v2 = copy(u), copy(v)
    f, k = Float32(feed), Float32(kill)
    frames = Array{UInt8}(undef, n, n, REACTION_FRAMES)
    step = 0
    for frame in 1:REACTION_FRAMES
        target = round(Int, REACTION_STEPS * ((frame - 1) / (REACTION_FRAMES - 1))^1.6)
        while step < target
            reaction_step!(u2, v2, u, v, f, k)
            u, u2 = u2, u
            v, v2 = v2, v
            step += 1
        end
        @inbounds for j in 1:n, i in 1:n
            frames[i, j, frame] = concentration_byte(v[i + 1, j + 1])
        end
    end
    return frames
end

# --- Double pendulum -------------------------------------------------------
# Equal masses and arm lengths (1 kg, 1 m). Angles are measured from hanging down.

const GRAVITY = 9.81
const PENDULUM_COUNT = 24
const PENDULUM_FPS = 30
const PENDULUM_SECONDS = 24
const PENDULUM_SPREAD = 1.0e-4   # radians between neighbouring starting angles

const PendulumState = NTuple{4, Float64}   # θ1, θ2, ω1, ω2

@inline function pendulum_rates((a1, a2, w1, w2)::PendulumState)
    s, c = sincos(a1 - a2)
    denominator = 3.0 - cos(2.0 * (a1 - a2))
    d1 = (-3.0 * GRAVITY * sin(a1) - GRAVITY * sin(a1 - 2.0 * a2) - 2.0 * s * (w2^2 + w1^2 * c)) / denominator
    d2 = (2.0 * s * (2.0 * w1^2 + 2.0 * GRAVITY * cos(a1) + w2^2 * c)) / denominator
    return (w1, w2, d1, d2)
end

@inline function rk4(state::PendulumState, dt::Float64)
    k1 = pendulum_rates(state)
    k2 = pendulum_rates(state .+ (dt / 2) .* k1)
    k3 = pendulum_rates(state .+ (dt / 2) .* k2)
    k4 = pendulum_rates(state .+ dt .* k3)
    return state .+ (dt / 6) .* (k1 .+ 2.0 .* k2 .+ 2.0 .* k3 .+ k4)
end

function pendulum_energy((a1, a2, w1, w2)::PendulumState)
    kinetic = w1^2 + 0.5 * w2^2 + w1 * w2 * cos(a1 - a2)
    return kinetic - 2.0 * GRAVITY * cos(a1) - GRAVITY * cos(a2)
end

"""
    simulate_pendulums(a1, a2)

Release `PENDULUM_COUNT` pendulums from almost the same position. Returns the
angles as `2 × count × frames` Float32 and the worst energy error, relative to
the energy range of the system.
"""
function simulate_pendulums(a1::Float64, a2::Float64)
    substeps = 16
    dt = 1.0 / (PENDULUM_FPS * substeps)
    frames = PENDULUM_FPS * PENDULUM_SECONDS
    angles = Array{Float32}(undef, 2, PENDULUM_COUNT, frames)
    worst = 0.0
    for p in 1:PENDULUM_COUNT
        state = (a1 + (p - 1) * PENDULUM_SPREAD, a2, 0.0, 0.0)
        initial = pendulum_energy(state)
        for frame in 1:frames
            angles[1, p, frame] = state[1]
            angles[2, p, frame] = state[2]
            for _ in 1:substeps
                state = rk4(state, dt)
            end
        end
        worst = max(worst, abs(pendulum_energy(state) - initial) / (6.0 * GRAVITY))
    end
    return angles, worst
end

# Seconds until either arm swings over the top, or Inf within `limit` seconds.
function flip_time(a1::Float64, a2::Float64, limit::Float64)
    # Not enough energy for either arm to ever reach the top.
    2.0 * cos(a1) + cos(a2) > 1.0 && return Inf
    dt = 0.01
    state = (a1, a2, 0.0, 0.0)
    for n in 1:round(Int, limit / dt)
        state = rk4(state, dt)
        (abs(state[1]) > pi || abs(state[2]) > pi) && return n * dt
    end
    return Inf
end
