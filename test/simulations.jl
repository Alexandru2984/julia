using CodecZlib

function unpack(body)
    len = Int(ltoh(reinterpret(UInt32, body[1:4])[1]))
    return JSON3.read(String(body[5:4+len])), body[5+len:end]
end

@testset "heat: insulated and conserved without held sources" begin
    paint = fill(JSBL.EMPTY, 48, 48)
    paint[10:14, 10:14] .= JSBL.HOT
    n = JSBL.HEAT_GRID + 2
    field, open_cell = zeros(Float32, n, n), zeros(Float32, n, n)
    open_cell[2:end-1, 2:end-1] .= 1
    field[20:28, 20:28] .= 1
    next = copy(field)
    before = sum(field)
    for _ in 1:2_000
        JSBL.heat_step!(next, field, open_cell, zeros(Float32, n, n), ones(Float32, n, n), 0.24f0)
        field, next = next, field
    end
    @test sum(field) ≈ before rtol = 1e-3
    @test maximum(field) < 1
end

@testset "heat: walls block, held sources stay, mirrored input mirrors output" begin
    paint = fill(JSBL.EMPTY, 48, 48)
    paint[5:8, 20:24] .= JSBL.HOT
    paint[24, :] .= JSBL.WALL           # a full wall splits the plate
    frames = JSBL.simulate_heat(paint, true)
    @test all(==(0x00), frames[47:48, :, :])
    @test all(==(0x80), frames[49:end, :, end])   # far side never warms up
    @test all(==(0xff), frames[9:16, 39:48, end])
    @test JSBL.simulate_heat(reverse(paint; dims = 2), true) == reverse(frames; dims = 2)
    cold = map(c -> c == JSBL.HOT ? JSBL.COLD : c, paint)
    @test Int.(JSBL.simulate_heat(cold, true)[1:46, :, end]) == 256 .- Int.(frames[1:46, :, end])
end

@testset "heat: painted cells survive the URL round trip" begin
    paint = JSBL.HeatCell.(rand(0x00:0x03, 48, 48))
    text = JSBL.encode_cells(paint)
    @test length(text) == JSBL.HEAT_CELLS_LENGTH
    @test JSBL.decode_cells(text) == paint
end

@testset "reaction-diffusion: deterministic, bounded and alive" begin
    a = JSBL.simulate_reaction(0.0367, 0.0649, 3)
    @test a == JSBL.simulate_reaction(0.0367, 0.0649, 3)
    @test a != JSBL.simulate_reaction(0.0367, 0.0649, 4)
    @test maximum(a[:, :, end]) > 0x40
    @test minimum(a[:, :, end]) == 0x00
    u, v = JSBL.seed_reaction(64, 1, 4)
    u2, v2 = copy(u), copy(v)
    for _ in 1:3_000
        JSBL.reaction_step!(u2, v2, u, v, 0.0545f0, 0.062f0)
        u, u2, v, v2 = u2, u, v2, v
    end
    @test all(x -> 0 <= x <= 1, u[2:end-1, 2:end-1])
    @test all(x -> 0 <= x <= 1, v[2:end-1, 2:end-1])
end

@testset "pendulum: conserves energy, rests at the bottom, swings at the right rate" begin
    _, error = JSBL.simulate_pendulums(2.0, 2.5)
    @test error < 1e-5
    still, _ = JSBL.simulate_pendulums(0.0, 0.0)
    @test all(iszero, still[:, 1, :])
    # Small swings follow the slow normal mode, ω² = g(2 - √2), with θ2 = √2 θ1.
    state = (0.001, 0.001 * sqrt(2), 0.0, 0.0)
    period = 2pi / sqrt(JSBL.GRAVITY * (2 - sqrt(2)))
    for _ in 1:2_000
        state = JSBL.rk4(state, period / 2_000)
    end
    @test state[1] ≈ 0.001 rtol = 1e-4
    @test state[2] ≈ 0.001 * sqrt(2) rtol = 1e-4
    @test JSBL.flip_time(0.1, 0.1, 5.0) == Inf
    @test JSBL.flip_time(3.0, 3.0, 25.0) < 25
end

@testset "sim: payloads are self-describing and honour Accept-Encoding" begin
    for (path, expected) in (
        "/sim/heat" => 96 * 96 * 72,
        "/sim/reaction-diffusion" => 128 * 128 * 60,
        "/sim/double-pendulum" => 2 * 24 * 720 * 4,
    )
        plain = JSBL.app(HTTP.Request("GET", path))
        zipped = JSBL.app(HTTP.Request("GET", path, ["Accept-Encoding" => "gzip, br"]))
        @test plain.status == zipped.status == 200
        @test HTTP.header(plain, "Content-Encoding") == ""
        @test HTTP.header(zipped, "Content-Encoding") == "gzip"
        @test transcode(GzipDecompressor, zipped.body) == plain.body
        meta, data = unpack(plain.body)
        @test length(data) == expected
        @test meta.frames > 0
    end
end

@testset "maps: committed files have the expected shape" begin
    for name in JSBL.STATIC_MAPS
        @test size(JSBL.load_map(name)) == (JSBL.STATIC_MAP_SIZE, JSBL.STATIC_MAP_SIZE)
    end
end
