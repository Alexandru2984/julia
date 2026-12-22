using CodecZlib

# Minimal PNG writer for 8-bit indexed images. Every picture on the site is a
# matrix of palette indices, so one encoder covers renders, maps and social
# previews, and switching palette only changes the PLTE chunk.

const PNG_SIGNATURE = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

# PNG uses the zlib CRC-32 polynomial. Julia's stdlib only ships CRC-32C.
const CRC32_TABLE = let table = Vector{UInt32}(undef, 256)
    for n in 0:255
        c = UInt32(n)
        for _ in 1:8
            c = isodd(c) ? (0xedb88320 ⊻ (c >> 1)) : (c >> 1)
        end
        table[n + 1] = c
    end
    table
end

function crc32(chunks...)
    c = 0xffffffff
    for chunk in chunks, byte in chunk
        c = @inbounds CRC32_TABLE[((c ⊻ byte) & 0xff) + 1] ⊻ (c >> 8)
    end
    return c ⊻ 0xffffffff
end

function write_chunk(io::IO, kind::String, data::Vector{UInt8})
    name = Vector{UInt8}(kind)
    write(io, hton(UInt32(length(data))), name, data, hton(crc32(name, data)))
    return nothing
end

"""
    encode_png(pixels, palette)

Encode a `width × height` matrix of palette indices (0-255). The first
dimension is x, so rows of the image are contiguous in memory.
"""
function encode_png(pixels::Matrix{UInt8}, palette::Vector{NTuple{3, UInt8}})
    length(palette) == 256 || throw(ArgumentError("palette must have 256 colours"))
    width, height = size(pixels)
    raw = Vector{UInt8}(undef, (width + 1) * height)
    for y in 1:height
        offset = (y - 1) * (width + 1)
        raw[offset + 1] = 0x00  # filter: none
        copyto!(raw, offset + 2, pixels, (y - 1) * width + 1, width)
    end
    io = IOBuffer()
    write(io, PNG_SIGNATURE)
    header = IOBuffer()
    write(header, hton(UInt32(width)), hton(UInt32(height)), 0x08, 0x03, 0x00, 0x00, 0x00)
    write_chunk(io, "IHDR", take!(header))
    write_chunk(io, "PLTE", collect(Iterators.flatten(palette)))
    write_chunk(io, "IDAT", transcode(ZlibCompressor(level = 4), raw))
    write_chunk(io, "IEND", UInt8[])
    return take!(io)
end
