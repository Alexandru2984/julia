# A palette is also the page theme: `ground` is both the page background and the
# colour far away from the set, so pictures sit directly on the page.
struct Palette
    ground::UInt32
    stops::Vector{Pair{Float64, UInt32}}
    inside::UInt32
end

const PALETTES = Dict(
    "plum" => Palette(0xe7e4f1, [0.16 => 0xe7e4f1, 0.42 => 0xb9a2da, 0.62 => 0x9558b2, 0.80 => 0xcb3c33, 0.93 => 0xf0b148, 1.0 => 0xfff3cf], 0x1f1338),
    "night" => Palette(0x1b1438, [0.16 => 0x1b1438, 0.42 => 0x48338f, 0.62 => 0x9558b2, 0.80 => 0xe9736b, 0.93 => 0xf7c873, 1.0 => 0xfffbe6], 0x0c0720),
    "moss" => Palette(0xdfe9e0, [0.16 => 0xdfe9e0, 0.42 => 0x8fc18b, 0.62 => 0x389826, 0.80 => 0x135a4a, 0.93 => 0xe0b43c, 1.0 => 0xfdf6cf], 0x0c2a22),
    "tide" => Palette(0x0d2b3e, [0.16 => 0x0d2b3e, 0.42 => 0x1c5f80, 0.62 => 0x3fa7ae, 0.80 => 0xb5dfb8, 0.93 => 0xf4e6a2, 1.0 => 0xffffff], 0x061722),
)
const DEFAULT_PALETTE = "plum"

channels(rgb::UInt32) = ((rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff)

function palette_colors(p::Palette)
    colors = Vector{NTuple{3, UInt8}}(undef, 256)
    colors[1] = UInt8.(channels(p.inside))
    for i in 1:255
        t = (i - 1) / 254
        k = findfirst(stop -> first(stop) >= t, p.stops)
        if k == 1
            colors[i + 1] = UInt8.(channels(last(p.stops[1])))
        else
            (t0, c0), (t1, c1) = p.stops[k - 1], p.stops[k]
            mix = (t - t0) / (t1 - t0)
            colors[i + 1] = ntuple(j -> round(UInt8, channels(c0)[j] + mix * (Float64(channels(c1)[j]) - channels(c0)[j])), 3)
        end
    end
    return colors
end

const PALETTE_COLORS = Dict(name => palette_colors(p) for (name, p) in PALETTES)

# Heat needs two directions: ambient (128) is the page ground, 129-255 warms up
# and 1-127 cools down. Index 0 marks walls.
const HEAT_STOPS = Dict(
    "plum" => (hot = (0xe59a8f, 0xcb3c33, 0x7d1420), cold = (0x9fb4e8, 0x4063d8, 0x1b2a7a)),
    "night" => (hot = (0x8a3358, 0xe9736b, 0xffe2a0), cold = (0x2f4aa8, 0x4f9be0, 0xc9f1ff)),
    "moss" => (hot = (0xe3bd74, 0xcf6a2c, 0x7a2412), cold = (0x86bfc4, 0x2b7f97, 0x0d3c5c)),
    "tide" => (hot = (0x8a5a4e, 0xf0905a, 0xfff0b8), cold = (0x1c5f80, 0x3fa7ae, 0xd6f7ee)),
)

function heat_colors(name::String)
    ground, inside = PALETTES[name].ground, PALETTES[name].inside
    stops = HEAT_STOPS[name]
    ramp(colors) = palette_colors(Palette(ground, [0.0 => ground, 0.3 => colors[1], 0.65 => colors[2], 1.0 => colors[3]], inside))
    hot, cold = ramp(stops.hot), ramp(stops.cold)
    return map(0:255) do index
        index == 0 && return UInt8.(channels(inside))
        distance = min(abs(index - 128), 127) / 127
        return (index >= 128 ? hot : cold)[2 + round(Int, 253 * distance)]
    end
end

const HEAT_COLORS = Dict(name => heat_colors(name) for name in keys(PALETTES))

hex(colors) = bytes2hex(collect(Iterators.flatten(colors)))

"Colour tables for the browser, which paints simulation frames itself."
palettes_payload() = Dict(name => Dict("ramp" => hex(PALETTE_COLORS[name]), "heat" => hex(HEAT_COLORS[name])) for name in keys(PALETTES))
