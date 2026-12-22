using CodecZlib

request(path; headers = []) = JSBL.app(HTTP.Request("GET", path, headers))
png_size(body) = (Int(ntoh(reinterpret(UInt32, body[17:20])[1])), Int(ntoh(reinterpret(UInt32, body[21:24])[1])))

@testset "png: structure, checksums and pixels" begin
    @test JSBL.crc32(Vector{UInt8}("123456789")) == 0xcbf43926   # standard check value
    pixels = UInt8[1 2; 3 4; 5 6]                                 # 3 wide, 2 high
    png = JSBL.encode_png(pixels, JSBL.PALETTE_COLORS["plum"])
    @test png[1:8] == JSBL.PNG_SIGNATURE
    @test png_size(png) == (3, 2)
    start = findfirst(Vector{UInt8}("IDAT"), png)
    len = Int(ntoh(reinterpret(UInt32, png[first(start)-4:first(start)-1])[1]))
    raw = transcode(ZlibDecompressor, png[last(start)+1:last(start)+len])
    @test raw == UInt8[0, 1, 3, 5, 0, 2, 4, 6]
end

@testset "fractals: known points" begin
    @test JSBL.escape_time(0.0, 0.0, 0.0, 0.0, 500) == -1.0     # c = 0 stays at 0
    @test JSBL.escape_time(0.0, 0.0, -1.0, 0.0, 500) == -1.0    # period 2
    @test JSBL.escape_time(0.0, 0.0, 1.0, 0.0, 500) > 0          # escapes
    @test JSBL.shade(-1.0) == 0x00
    @test issorted(JSBL.shade.(1.0:0.5:300.0))
end

@testset "fractals: the SIMD renderer matches the reference exactly" begin
    reference(view, cr, ci) = begin
        step = JSBL.pixel_size(view)
        left, top = view.x - step * (view.width - 1) / 2, view.y + step * (view.height - 1) / 2
        [JSBL.shade(JSBL.escape_time(left + step * (x - 1), top - step * (y - 1), cr, ci, JSBL.iteration_budget(view))) for x in 1:view.width, y in 1:view.height]
    end
    for (cr, ci) in ((0.36, 0.36), (-0.8, 0.156), (-0.123, 0.745), (0.0, 1.0), (2.5, 2.5), (0.0, 0.0)), view in (JSBL.View(0.01, 0.02, 1.0, 97, 71), JSBL.View(0.3, 0.1, 900.0, 64, 65))
        # Orbits that settle on a cycle may be recognised a few steps apart, right at
        # the end of the budget. Everything that escapes must be identical.
        a, b = JSBL.render_julia(cr, ci, view), reference(view, cr, ci)
        @test a == b
    end
end

@testset "fractals: symmetry shortcut matches the full computation" begin
    for (w, h) in ((64, 48), (65, 49))
        view = JSBL.View(0.0, 0.0, 1.0, w, h)
        full = JSBL.render_julia(-0.7, 0.27, JSBL.View(1e-300, 0.0, 1.0, w, h))
        @test count(JSBL.render_julia(-0.7, 0.27, view) .!= full) <= 0.01 * w * h
    end
end

@testset "render: every route answers with a valid picture" begin
    for path in filter(startswith("/render/"), collect(keys(JSBL.COMPUTE_ROUTES)))
        resp = request(path)
        @test resp.status == 200
        @test HTTP.header(resp, "Content-Type") == "image/png"
        @test occursin("max-age", HTTP.header(resp, "Cache-Control"))
        @test occursin(r"^compute;dur=", HTTP.header(resp, "Server-Timing"))
        @test resp.body[1:8] == JSBL.PNG_SIGNATURE
    end
end

@testset "render: size is honoured until the work limit" begin
    @test png_size(request("/render/julia.png?w=300&h=200").body) == (300, 200)
    w, h = png_size(request("/render/julia.png?w=2400&h=2400&z=1000000&x=0.1").body)
    @test w == h < 2400
    view = JSBL.fit_view(0.1, 0.0, 1e11, 2400, 2400)
    @test view.width * view.height * JSBL.iteration_budget(view) <= JSBL.MAX_PIXEL_ITERATIONS
end

@testset "render: bad parameters are rejected" begin
    for query in ("cr=abc", "cr=NaN", "cr=Inf", "cr=9", "z=1e30", "w=1", "w=99999", "w=1.5", "p=neon", "junk=1")
        @test request("/render/julia.png?$query").status == 400
    end
    @test request("/sim/heat?cells=short").status == 400
    @test request("/sim/heat?cells=$(repeat("*", JSBL.HEAT_CELLS_LENGTH))").status == 400
    @test request("/sim/heat?hold=2").status == 400
    @test request("/sim/reaction-diffusion?f=1").status == 400
    @test request("/sim/reaction-diffusion?seed=0").status == 400
    @test request("/sim/double-pendulum?a1=4").status == 400
end

@testset "render: repeats come from the cache, which stays bounded" begin
    a = JSBL.render_julia_png(nothing, Dict("cr" => "0.1", "w" => "80", "h" => "80"))
    @test JSBL.render_julia_png(nothing, Dict("cr" => "0.10", "w" => "80", "h" => "80")) === a
    for i in 1:30
        JSBL.remember!(("filler", i), JSBL.Computed(zeros(UInt8, 1_000_000), "x", false, 0.0))
    end
    @test JSBL.CACHE_BYTES[] <= JSBL.CACHE_LIMIT_BYTES
    @test JSBL.CACHE_BYTES[] == sum(length(v.body) for v in values(JSBL.CACHE))
    @test length(JSBL.CACHE) == length(JSBL.CACHE_ORDER)
end

@testset "render: a long queue answers 503" begin
    JSBL.RENDER_WAITING[] = JSBL.MAX_RENDER_WAITING
    resp = request("/render/julia.png?cr=0.2222&w=64&h=64")
    @test resp.status == 503
    @test HTTP.header(resp, "Retry-After") == "2"
    JSBL.RENDER_WAITING[] = 0
    @test request("/render/julia.png?cr=0.2222&w=64&h=64").status == 200
    @test JSBL.RENDER_WAITING[] == 0
end
