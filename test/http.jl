@testset "http: GET /health returns status and runtime info" begin
    with_fresh_db() do
        resp = JSBL.app(HTTP.Request("GET", "/health"))
        @test resp.status == 200
        body = JSON3.read(String(resp.body))
        @test body.status == "ok"
        @test haskey(body, :threads)
        @test haskey(body, :max_concurrent_benchmarks)
    end
end

page(path; accept = "text/html") = JSBL.app(HTTP.Request("GET", path, ["Accept" => accept]))

@testset "http: every page renders completely" begin
    for path in JSBL.NAV_ORDER
        resp = page(path)
        html = String(copy(resp.body))
        @test resp.status == 200
        @test occursin("text/html", HTTP.header(resp, "Content-Type"))
        @test !occursin("{{", html)
        @test count("<h1", html) == 1
        @test count("aria-current=\"page\"", html) == 1
        @test occursin("<link rel=\"canonical\" href=\"https://julia.micutu.com$path\">", html)
        title = match(r"<title>(.*?)</title>", html)[1]
        description = match(r"name=\"description\" content=\"(.*?)\"", html)[1]
        @test length(title) <= 70
        @test 70 <= length(description) <= 165
        # Everything a page refers to on this site must exist, social image included.
        for m in eachmatch(r"(?:src|href|data-render|content)=\"(?:https://julia\.micutu\.com)?(/[^\"]*)\"", html)
            target = rstrip(replace(m[1], "&amp;" => "&"), '?')
            @test JSBL.app(HTTP.Request("GET", first(split(target, '#')))).status == 200
        end
    end
end

@testset "http: shared links describe the shared picture" begin
    html = String(page("/?cr=-0.8&ci=0.156").body)
    @test occursin("og:image\" content=\"https://julia.micutu.com/render/julia.png?cr=-0.8&amp;ci=0.156&amp;w=1200", html)
    @test occursin("og:url\" content=\"https://julia.micutu.com/?ci=0.156&amp;cr=-0.8\"", html)
    # Broken or hostile values fall back to the defaults and are never echoed.
    for bad in ("cr=%22%3E%3Cscript%3Ealert(1)%3C/script%3E", "cr=1e999", "utm_source=%3Cscript%3Ealert(1)")
        html = String(page("/?$bad").body)
        @test occursin("cr=0.36", html)
        @test !occursin("alert(1)", html)
    end
end

@testset "http: assets are versioned and typed" begin
    version = JSBL.site().version
    for (name, type) in ("site.css" => "text/css", "fractal.js" => "text/javascript", "fonts/commissioner.woff2" => "font/woff2")
        fresh = JSBL.app(HTTP.Request("GET", "/assets/$version/$name"))
        @test fresh.status == 200
        @test occursin(type, HTTP.header(fresh, "Content-Type"))
        @test occursin("immutable", HTTP.header(fresh, "Cache-Control"))
        @test HTTP.header(JSBL.app(HTTP.Request("GET", "/assets/old/$name")), "Cache-Control") == "no-store"
    end
    css = String(copy(JSBL.site().assets["site.css"].body))
    for (name, palette) in JSBL.PALETTES   # pictures must melt into the page
        ground = "#" * string(palette.ground; base = 16, pad = 6)
        @test occursin(Regex("data-theme=\"$name\"\\] \\{[^}]*--ground: $ground;"), css)
    end
end

@testset "http: robots, sitemap and icons" begin
    robots = String(page("/robots.txt").body)
    @test occursin("Sitemap: https://julia.micutu.com/sitemap.xml", robots)
    sitemap = String(page("/sitemap.xml").body)
    @test count("<loc>", sitemap) == length(JSBL.NAV_ORDER)
    @test startswith(sitemap, "<?xml")
    for icon in ("/favicon.ico", "/favicon.png", "/apple-touch-icon.png")
        @test HTTP.header(page(icon), "Content-Type") == "image/png"
    end
end

@testset "http: shared run pages" begin
    with_fresh_db() do
        details = JSON3.write(Dict("title" => "T", "question" => "Is <b> safe?", "verdict" => "A \"clear\" win.", "variants" => []))
        id = JSBL.insert_run!("matrix", "10x10", 1.0, "{}", details)
        resp = page("/r/$id")
        html = String(resp.body)
        @test resp.status == 200
        @test occursin("Is &lt;b&gt; safe?", html)
        @test !occursin("Is <b> safe?", html)
        @test occursin("noindex", html)
        for missing_run in ("/r/aaaaaaaaaaaa", "/r/x", "/r/")
            @test page(missing_run).status == 404
        end
        bare = JSBL.insert_run!("matrix", "10x10", 1.0, "{}")
        @test page("/r/$bare").status == 404
    end
end

@testset "http: browsers get an HTML 404, API clients get JSON" begin
    @test occursin("text/html", HTTP.header(page("/nope"), "Content-Type"))
    @test page("/nope").status == 404
    @test occursin("application/json", HTTP.header(page("/api/nope"), "Content-Type"))
    @test JSBL.app(HTTP.Request("POST", "/")).status == 404
end

@testset "http: unknown route returns 404 JSON" begin
    resp = JSBL.app(HTTP.Request("GET", "/nope"))
    @test resp.status == 404
    @test occursin("application/json", HTTP.header(resp, "Content-Type"))
end

@testset "http: static routing blocks path traversal" begin
    # Only a fixed allow-list of paths is served statically; anything trying
    # to escape web/ falls through to a 404 instead of reading the file.
    for evil in ["/../src/storage.jl", "/../../etc/passwd", "/..%2f..%2fetc%2fpasswd", "/assets/x/../layout.html", "/assets/x/../../src/routes.jl"]
        r = JSBL.app(HTTP.Request("GET", evil))
        @test r.status == 404
    end
end

@testset "http: invalid benchmark requests return 400" begin
    with_fresh_db() do
        missing_field = JSBL.app(HTTP.Request("POST", "/api/benchmark/matrix",
            ["Content-Type" => "application/json"], "{}"))
        @test missing_field.status == 400
        out_of_range = JSBL.app(HTTP.Request("POST", "/api/benchmark/matrix",
            ["Content-Type" => "application/json"], "{\"n\":99999}"))
        @test out_of_range.status == 400
        bad_json = JSBL.app(HTTP.Request("POST", "/api/benchmark/matrix",
            ["Content-Type" => "application/json"], "not json"))
        @test bad_json.status == 400
    end
end

@testset "http: oversized request body is rejected" begin
    with_fresh_db() do
        oversized = "{\"n\":" * repeat("0", 5000) * "1}"  # > MAX_BODY_BYTES (4096)
        r = JSBL.app(HTTP.Request("POST", "/api/benchmark/matrix",
            ["Content-Type" => "application/json"], oversized))
        @test r.status == 400
    end
end

@testset "http: job lookup requires the matching token" begin
    with_fresh_db() do
        no_token = JSBL.app(HTTP.Request("GET", "/api/jobs/some-id"))
        @test no_token.status == 404
        job = JSBL.create_job!("matrix", "{\"n\":10}", "10x10")
        ok = JSBL.app(HTTP.Request("GET", "/api/jobs/$(job["public_id"])",
            ["X-Job-Token" => job["access_token"]]))
        @test ok.status == 200
        wrong = JSBL.app(HTTP.Request("GET", "/api/jobs/$(job["public_id"])",
            ["X-Job-Token" => "wrong-token"]))
        @test wrong.status == 404
    end
end

@testset "http: valid benchmark request queues a job (202)" begin
    with_fresh_db() do
        resp = JSBL.app(HTTP.Request("POST", "/api/benchmark/matrix",
            ["Content-Type" => "application/json"], "{\"n\":10}"))
        @test resp.status == 202
        body = JSON3.read(String(resp.body))
        @test haskey(body, :job_id)
        @test haskey(body, :job_token)
        @test body.status == "queued"
        # The handler spawns the benchmark on a worker thread. Wait for it to
        # finish *inside* this withenv block so its async db() call resolves
        # the temp data dir, never the restored (production) environment.
        jid = String(body.job_id)
        tok = String(body.job_token)
        finished = false
        for _ in 1:200
            job = JSBL.get_job(jid, tok)
            if job !== nothing && job["status"] in ("done", "failed")
                finished = true
                @test job["status"] == "done"
                run = JSON3.read(String(JSBL.app(HTTP.Request("GET", "/api/runs/$(job["result"]["run_id"])")).body)).run
                @test run.benchmark_type == "matrix"
                @test length(run.details.variants) == 3
                break
            end
            sleep(0.05)
        end
        @test finished
    end
end

@testset "http: HEAD mirrors GET without a body" begin
    for path in ("/", "/render/heat.png", "/nope")
        get = JSBL.app(HTTP.Request("GET", path))
        head = JSBL.app(HTTP.Request("HEAD", path))
        @test head.status == get.status
        @test isempty(head.body)
        @test HTTP.header(head, "Content-Length") == string(length(get.body))
        @test HTTP.header(head, "Content-Type") == HTTP.header(get, "Content-Type")
    end
end

@testset "http: a full queue answers 429, not 400" begin
    with_fresh_db() do
        withenv("MAX_QUEUED_JOBS" => "1") do
            JSBL.create_job!("matrix", "{}", "a")
            resp = JSBL.app(HTTP.Request("POST", "/api/benchmark/matrix",
                ["Content-Type" => "application/json"], "{\"n\":10}"))
            @test resp.status == 429
            @test HTTP.header(resp, "Retry-After") == "10"
        end
    end
end

@testset "http: unknown or malformed run ids return 404" begin
    with_fresh_db() do
        for id in ("aaaaaaaaaaaa", "short", "", "../../etc/pa", "aaaaaaaaaaaa'--")
            @test JSBL.app(HTTP.Request("GET", "/api/runs/$id")).status == 404
        end
    end
end
