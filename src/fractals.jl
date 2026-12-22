# Escape-time renderer for Julia sets and the Mandelbrot map.

const ESCAPE_RADIUS2 = 256.0

# Smooth iteration count for z -> z^2 + c, or -1.0 when the orbit stays bounded.
# The periodicity check exits early on interior points, which otherwise cost the
# full iteration budget.
@inline function escape_time(zr::Float64, zi::Float64, cr::Float64, ci::Float64, max_iter::Int)
    saved_r, saved_i = zr, zi
    check_at = 8
    for n in 1:max_iter
        r2 = zr * zr
        i2 = zi * zi
        if r2 + i2 > ESCAPE_RADIUS2
            return n - log2(0.5 * log2(r2 + i2))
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
@inline function shade(nu::Float64)
    nu < 0.0 && return 0x00
    t = 1.0 - exp(-max(nu - 1.0, 0.0) / 22.0)
    return unsafe_trunc(UInt8, 1.0 + 254.0 * t)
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

iteration_budget(view::View) = clamp(round(Int, 260 + 70 * log2(max(view.zoom, 1.0))), 260, 1400)

function render_julia(cr::Float64, ci::Float64, view::View)
    pixels = Matrix{UInt8}(undef, view.width, view.height)
    max_iter = iteration_budget(view)
    step = pixel_size(view)
    left = view.x - step * (view.width - 1) / 2
    top = view.y + step * (view.height - 1) / 2
    # Julia sets are symmetric under z -> -z, so a centred view needs half the work.
    symmetric = view.x == 0.0 && view.y == 0.0
    rows = symmetric ? cld(view.height, 2) : view.height
    for py in 1:rows
        zi = top - step * (py - 1)
        for px in 1:view.width
            @inbounds pixels[px, py] = shade(escape_time(left + step * (px - 1), zi, cr, ci, max_iter))
        end
    end
    if symmetric
        for py in rows+1:view.height, px in 1:view.width
            @inbounds pixels[px, py] = pixels[view.width - px + 1, view.height - py + 1]
        end
    end
    return pixels
end

# The parameter map: same iteration, but c is the pixel and z starts at 0.
const MANDELBROT_BOUNDS = (left = -2.1, right = 0.7, bottom = -1.4, top = 1.4)

function render_mandelbrot(size::Int; max_iter::Int = 400)
    pixels = Matrix{UInt8}(undef, size, size)
    b = MANDELBROT_BOUNDS
    for py in 1:size
        ci = b.top - (b.top - b.bottom) * (py - 0.5) / size
        for px in 1:size
            cr = b.left + (b.right - b.left) * (px - 0.5) / size
            @inbounds pixels[px, py] = shade(escape_time(0.0, 0.0, cr, ci, max_iter))
        end
    end
    return pixels
end
