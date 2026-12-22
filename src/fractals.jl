# Escape-time renderer for Julia sets and the Mandelbrot map.

const ESCAPE_RADIUS2 = 256.0

# Fractional step at which |z| passes the escape radius. Single precision is far
# finer than the 255 shades it ends up as, and noticeably faster.
@inline smooth(n::Int, magnitude2::Float64) = n - log2(0.5f0 * log2(Float32(magnitude2)))

# Smooth iteration count for z -> z^2 + c, or -1.0 when the orbit stays bounded.
# This is the readable reference; pictures use `escape_field!` below. The periodicity check exits early on interior points, which otherwise cost the
# full iteration budget.
@inline function escape_time(zr::Float64, zi::Float64, cr::Float64, ci::Float64, max_iter::Int)
    saved_r, saved_i = zr, zi
    check_at = 8
    for n in 1:max_iter
        r2 = zr * zr
        i2 = zi * zi
        if r2 + i2 > ESCAPE_RADIUS2
            return smooth(n, r2 + i2)
        end
        zi = muladd(2.0 * zr, zi, ci)
        zr = r2 - i2 + cr
        if abs(zr - saved_r) + abs(zi - saved_i) < 1e-13
            return -1.0
        end
        if n == check_at
            saved_r, saved_i = zr, zi
            check_at *= 2
        end
    end
    return -1.0
end

# Index 0 is the inside of the set. 1-255 run from far away to the boundary. The
# mapping depends only on the escape time, so colours stay put while c moves.
const SHADE_STEPS = 32   # table entries per iteration
const SHADES = [unsafe_trunc(UInt8, 1.0 + 254.0 * (1.0 - exp(-max(i / SHADE_STEPS - 1.0, 0.0) / 22.0))) for i in 0:SHADE_STEPS*220]

@inline function shade(nu::Real)
    nu < 0 && return 0x00
    return @inbounds SHADES[min(unsafe_trunc(Int, nu * SHADE_STEPS) + 1, length(SHADES))]
end

const LANES = 16
const CHUNK = 8

"""
    escape_field!(pixels, count, start, max_iter)

Shade pixels `1:count`, where `start(index)` gives `(zr, zi, cr, ci)`. The result is
the same as calling `escape_time` per pixel, but up to three times faster where
orbits are long: a batch of them advances together with SIMD, and a finished orbit hands its lane to the
next pixel. Lanes run `CHUNK` steps between checks, so an orbit that escaped is
replayed from the start of the chunk to find the exact step.
"""
function escape_field!(pixels::Matrix{UInt8}, count::Int, start::F, max_iter::Int) where {F}
    zr, zi, cr, ci, kept_r, kept_i, saved_r, saved_i = ntuple(_ -> zeros(LANES), 8)
    steps, check_at, target = zeros(Int, LANES), fill(CHUNK, LANES), zeros(Int, LANES)
    next, active = 1, 0
    @inbounds for lane in 1:min(LANES, count)
        zr[lane], zi[lane], cr[lane], ci[lane] = start(next)
        saved_r[lane], saved_i[lane] = zr[lane], zi[lane]
        target[lane] = next
        next += 1
        active += 1
    end
    @inbounds while active > 0
        copyto!(kept_r, zr)
        copyto!(kept_i, zi)
        for _ in 1:CHUNK
            @simd ivdep for lane in 1:LANES
                r, i = zr[lane], zi[lane]
                zi[lane] = muladd(2.0 * r, i, ci[lane])
                zr[lane] = r * r - i * i + cr[lane]
            end
        end
        for lane in 1:LANES
            target[lane] == 0 && continue
            r, i = zr[lane], zi[lane]
            steps[lane] += CHUNK
            nu::Float64 = if !(r * r + i * i <= ESCAPE_RADIUS2)   # also true for NaN after overflow
                replay(kept_r[lane], kept_i[lane], cr[lane], ci[lane], steps[lane] - CHUNK, max_iter)
            elseif steps[lane] >= max_iter || abs(r - saved_r[lane]) + abs(i - saved_i[lane]) < 1e-13
                -1.0
            else
                if steps[lane] >= check_at[lane]
                    saved_r[lane], saved_i[lane] = r, i
                    check_at[lane] *= 2
                end
                continue
            end
            pixels[target[lane]] = shade(nu)
            if next <= count
                zr[lane], zi[lane], cr[lane], ci[lane] = start(next)
                saved_r[lane], saved_i[lane] = zr[lane], zi[lane]
                steps[lane], check_at[lane], target[lane] = 0, CHUNK, next
                next += 1
            else
                zr[lane] = zi[lane] = cr[lane] = ci[lane] = 0.0
                target[lane] = 0
                active -= 1
            end
        end
    end
    return pixels
end

function replay(zr::Float64, zi::Float64, cr::Float64, ci::Float64, done::Int, max_iter::Int)
    for n in done+1:max_iter
        r2 = zr * zr
        i2 = zi * zi
        r2 + i2 > ESCAPE_RADIUS2 && return smooth(n, r2 + i2)
        zi = muladd(2.0 * zr, zi, ci)
        zr = r2 - i2 + cr
    end
    return -1.0
end

struct View
    x::Float64
    y::Float64
    zoom::Float64
    width::Int
    height::Int
end

# At zoom 1 the short side of the image spans 2.6 units.
pixel_size(view::View) = 2.6 / (view.zoom * min(view.width, view.height))

# Interior points usually leave early through the periodicity check, so a generous
# budget mostly costs time where it adds detail.
iteration_budget(view::View) = clamp(round(Int, 600 + 50 * log2(max(view.zoom, 1.0))), 600, 1800)

function render_julia(cr::Float64, ci::Float64, view::View)
    pixels = Matrix{UInt8}(undef, view.width, view.height)
    max_iter = iteration_budget(view)
    step = pixel_size(view)
    left = view.x - step * (view.width - 1) / 2
    top = view.y + step * (view.height - 1) / 2
    # Julia sets are symmetric under z -> -z, so a centred view needs half the work.
    symmetric = view.x == 0.0 && view.y == 0.0
    rows = symmetric ? cld(view.height, 2) : view.height
    escape_field!(pixels, view.width * rows, function (index)
        y, x = divrem(index - 1, view.width)
        return left + step * x, top - step * y, cr, ci
    end, max_iter)
    if symmetric
        for py in rows+1:view.height, px in 1:view.width
            @inbounds pixels[px, py] = pixels[view.width - px + 1, view.height - py + 1]
        end
    end
    return pixels
end

# The parameter map: same iteration, but c is the pixel and z starts at 0.
const MANDELBROT_BOUNDS = (left = -2.1, right = 0.7, bottom = -1.4, top = 1.4)

function render_mandelbrot(size::Int; max_iter::Int = 600)
    pixels = Matrix{UInt8}(undef, size, size)
    b = MANDELBROT_BOUNDS
    scale = (b.right - b.left) / size
    escape_field!(pixels, size * size, function (index)
        y, x = divrem(index - 1, size)
        return 0.0, 0.0, b.left + scale * (x + 0.5), b.top - scale * (y + 0.5)
    end, max_iter)
    return pixels
end
