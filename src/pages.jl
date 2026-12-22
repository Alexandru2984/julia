using SHA

# HTML pages and static assets. Everything under web/ is read into memory once at
# startup, so a deploy takes effect on restart and never half-way through a pull.

const WEB_DIR = joinpath(dirname(@__DIR__), "web")

public_origin() = rstrip(get(ENV, "PUBLIC_ORIGIN", "https://julia.micutu.com"), '/')

struct Asset
    body::Vector{UInt8}
    content_type::String
end

struct Site
    layout::String
    pages::Dict{String, String}
    assets::Dict{String, Asset}
    version::String     # hash of all assets, part of their URL
end

const CONTENT_TYPES = Dict(
    ".css" => "text/css; charset=utf-8",
    ".js" => "text/javascript; charset=utf-8",
    ".woff2" => "font/woff2",
    ".txt" => "text/plain; charset=utf-8",
)

function load_site(dir::String = WEB_DIR)
    assets = Dict{String, Asset}()
    root = joinpath(dir, "assets")
    digest = SHA256_CTX()
    for (folder, _, files) in walkdir(root), file in sort(files)
        name = replace(relpath(joinpath(folder, file), root), '\\' => '/')
        type = get(CONTENT_TYPES, splitext(file)[2], nothing)
        type === nothing && continue
        body = read(joinpath(folder, file))
        assets[name] = Asset(body, type)
        update!(digest, Vector{UInt8}(name))
        update!(digest, body)
    end
    pages = Dict(chopsuffix(file, ".html") => read(joinpath(dir, "pages", file), String) for file in readdir(joinpath(dir, "pages")))
    return Site(read(joinpath(dir, "layout.html"), String), pages, assets, bytes2hex(digest!(digest))[1:12])
end

const SITE = Ref{Union{Nothing, Site}}(nothing)
const SITE_LOCK = ReentrantLock()

# LAB_RELOAD=1 rereads web/ on every request while developing.
function site()
    lock(SITE_LOCK) do
        if SITE[] === nothing || get(ENV, "LAB_RELOAD", "") == "1"
            SITE[] = load_site()
        end
        return SITE[]
    end
end

escape_html(text) = replace(string(text), '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;", '\'' => "&#39;")

"Fill `{{name}}` slots. A slot without a value is a bug, so it throws."
fill_slots(template::String, values) = replace(template, r"\{\{(\w+)\}\}" => slot -> values[slot[3:end-2]])

# --- Page definitions --------------------------------------------------------

struct Page
    name::String                    # web/pages/<name>.html
    script::String
    nav::String
    title::String
    description::String
    image::Function                 # validated query -> social image path
    image_alt::String
    params::Function                # raw query -> validated parameters
    slots::Function                 # validated query -> values for the page body
end

query_string(pairs) = join(("$key=$value" for (key, value) in pairs), "&")
no_params(_) = (;)
no_slots(_) = Dict{String, String}()

const PRESETS = [
    ("Spiral dust", 0.36, 0.36),
    ("Douady's rabbit", -0.123, 0.745),
    ("Dragon", -0.8, 0.156),
    ("Snowflakes", -0.70176, -0.3842),
    ("Lightning", 0.0, 1.0),
    ("Basilica", -1.0, 0.0),
]

function preset_links()
    return join((
        """<li><a href="/?cr=$cr&amp;ci=$ci" data-cr="$cr" data-ci="$ci"><img src="/render/julia.png?cr=$cr&amp;ci=$ci&amp;w=320&amp;h=240&amp;p=plum" data-render="/render/julia.png?cr=$cr&amp;ci=$ci&amp;w=320&amp;h=240" width="320" height="240" loading="lazy" alt="">$(escape_html(name))</a></li>"""
        for (name, cr, ci) in PRESETS
    ), "\n    ")
end

# Any-typed values: a plain vector would promote the integer sizes to 1200.0.
function julia_url(c, width::Int, height::Int)
    query = Pair{String, Any}["cr" => c.cr, "ci" => c.ci]
    if (c.x, c.y, c.z) != (0.0, 0.0, 1.0)
        push!(query, "x" => c.x, "y" => c.y, "z" => c.z)
    end
    push!(query, "w" => width, "h" => height)
    return "/render/julia.png?" * query_string(query)
end

const BENCHMARK_FORMS = [
    ("matrix", "n" => ("Matrix size", 240)),
    ("heat-diffusion", "grid" => ("Grid size", 160), "steps" => ("Steps", 160)),
    ("monte-carlo-pi", "samples" => ("Random points", 250_000)),
    ("random-walk", "steps" => ("Steps", 100_000)),
    ("dataframe", "rows" => ("Rows", 100_000)),
]

function benchmark_sections()
    return join(map(BENCHMARK_FORMS) do (name, fields...)
        info = BENCHMARKS[name]
        limits = LIMITS[replace(name, "-" => "_")]
        inputs = join(map(fields) do (key, (label, default))
            lo, hi = limits[key]
            """<label>$label<input type="number" name="$key" value="$default" min="$lo" max="$hi" required></label>"""
        end)
        """
        <section class="bench" id="$name" aria-labelledby="$name-title">
          <div>
            <h2 id="$name-title">$(escape_html(info.question))</h2>
            <p>$(escape_html(info.explanation))</p>
            <form>$inputs<button type="submit">Run the test</button></form>
          </div>
          <div class="outcome" aria-live="polite"><p class="waiting idle">The timings will appear here.</p></div>
        </section>"""
    end, "\n")
end

const PAGES = Dict(
    "/" => Page(
        "home", "fractal.js", "Julia sets",
        "Julia set explorer: drag a point, see its fractal | Julia Lab",
        "Drag a point across the Mandelbrot set and watch its Julia set change as you move. Zoom in, save the picture or share the exact view. Computed live in Julia.",
        c -> julia_url(c, 1200, 630),
        "A Julia set rendered by Julia Lab",
        julia_params,
        c -> Dict("hero" => escape_html(julia_url(c, 1200, 900)), "presets" => preset_links()),
    ),
    "/heat" => Page(
        "heat", "heat.js", "Heat",
        "Heat equation simulator: paint a hot plate | Julia Lab",
        "Paint hot spots, cold spots and walls on a plate and watch the heat equation spread them out. An interactive simulation that runs in Julia.",
        h -> "/render/heat.png" * (h.cells == DEFAULT_CELLS && h.hold ? "" : "?" * query_string(("cells" => h.cells, "hold" => Int(h.hold)))),
        "Heat spreading across a painted plate",
        query -> (params = heat_params(query); decode_cells(params.cells); params),
        no_slots,
    ),
    "/reaction-diffusion" => Page(
        "reaction-diffusion", "reaction.js", "Patterns",
        "Reaction-diffusion explorer: the Gray-Scott map | Julia Lab",
        "Pick a feed and kill rate on the map and watch the Gray-Scott model grow coral, spots, worms or mazes. An interactive simulation that runs in Julia.",
        r -> "/render/reaction-diffusion.png?" * query_string(("f" => r.f, "k" => r.k, "seed" => r.seed)),
        "A pattern grown by the Gray-Scott model",
        reaction_params,
        no_slots,
    ),
    "/double-pendulum" => Page(
        "double-pendulum", "pendulum.js", "Pendulum",
        "Double pendulum simulator: see chaos begin | Julia Lab",
        "Release 24 double pendulums from almost the same position and see when they part ways. Choose the start on a map of chaos, computed in Julia.",
        s -> "/render/double-pendulum.png?" * query_string(["a1" => s.a1, "a2" => s.a2]),
        "Paths of 24 double pendulums drifting apart",
        pendulum_params,
        no_slots,
    ),
    "/benchmarks" => Page(
        "benchmarks", "benchmarks.js", "Benchmarks",
        "Julia benchmarks you can run: loops, BLAS, DataFrames | Julia Lab",
        "Does loop order matter? Is vectorised code faster? Run five small Julia benchmarks on a live server and compare repeated timings, not one lucky number.",
        _ -> "/render/julia.png?cr=-0.8&ci=0.156&w=1200&h=630",
        "A Julia set rendered by Julia Lab",
        no_params,
        _ -> Dict("benches" => benchmark_sections()),
    ),
)
const NAV_ORDER = ["/", "/heat", "/reaction-diffusion", "/double-pendulum", "/benchmarks"]

# --- Rendering ---------------------------------------------------------------

function navigation(current::AbstractString)
    return join((
        """<a href="$path"$(path == current ? " aria-current=\"page\"" : "")>$(PAGES[path].nav)</a>"""
        for path in NAV_ORDER
    ), "\n      ")
end

function html_response(body::String; status::Int = 200, cache::String = "no-cache")
    return HTTP.Response(status, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => cache], body)
end

function render_layout(; path, body, script, title, description, image, image_alt, share_url, canonical = public_origin() * path, robots = "", structured_data = "", status = 200)
    s = site()
    html = fill_slots(s.layout, Dict(
        "title" => escape_html(title),
        "description" => escape_html(description),
        "canonical" => escape_html(canonical),
        "share_url" => escape_html(share_url),
        "image" => escape_html(public_origin() * image),
        "image_alt" => escape_html(image_alt),
        "robots" => robots,
        "structured_data" => structured_data,
        "assets" => "/assets/$(s.version)",
        "script" => script,
        "nav" => navigation(path),
        "julia_version" => string(VERSION),
        "body" => body,
    ))
    return html_response(html; status)
end

function website_data()
    data = JSON3.write(Dict(
        "@context" => "https://schema.org",
        "@type" => "WebApplication",
        "name" => "Julia Lab",
        "url" => public_origin() * "/",
        "description" => PAGES["/"].description,
        "applicationCategory" => "EducationalApplication",
        "operatingSystem" => "Any",
        "isAccessibleForFree" => true,
        "offers" => Dict("@type" => "Offer", "price" => "0", "priceCurrency" => "EUR"),
    ))
    return """<script type="application/ld+json">$(replace(data, "<" => "\\u003c"))</script>"""
end

function page_response(path::String, query)
    page = PAGES[path]
    # A damaged link still opens the page, with the defaults.
    params, valid = try
        page.params(query), true
    catch err
        err isa ArgumentError || rethrow()
        page.params(Dict{String, String}()), false
    end
    kept = valid ? [key => query[key] for key in sort!(collect(keys(query))) if Symbol(key) in keys(params)] : []
    share = public_origin() * path * (isempty(kept) ? "" : "?" * join(("$k=$(HTTP.escapeuri(v))" for (k, v) in kept), "&"))
    return render_layout(;
        path,
        body = fill_slots(site().pages[page.name], page.slots(params)),
        script = page.script,
        title = page.title,
        description = page.description,
        image = page.image(params),
        image_alt = page.image_alt,
        share_url = share,
        structured_data = path == "/" ? website_data() : "",
    )
end

function not_found_page(path)
    return render_layout(;
        path = "", body = site().pages["404"], script = "plain.js",
        title = "Page not found | Julia Lab", description = "This page does not exist.",
        image = PAGES["/"].image(julia_params(Dict{String, String}())), image_alt = "A Julia set",
        share_url = public_origin() * "/", canonical = public_origin() * "/",
        robots = """<meta name="robots" content="noindex">""", status = 404,
    )
end

function shared_run_page(id::AbstractString)
    run = occursin(r"^[0-9A-Za-z]{12}$", id) ? get_run(String(id)) : nothing
    (run === nothing || run["details"] === nothing) && return not_found_page("/r/$id")
    details = run["details"]
    date = first(run["created_at"], 10)
    summary = "$(details["title"]), $(run["input_size"]), measured on $date with Julia on one small server."
    url = public_origin() * "/r/$id"
    return render_layout(;
        path = "/r/$id",
        body = fill_slots(site().pages["run"], Dict(
            "question" => escape_html(details["question"]),
            "verdict" => escape_html(details["verdict"]),
            "summary" => escape_html(summary),
            "benchmark" => escape_html(run["benchmark_type"]),
            "run_id" => escape_html(id),
        )),
        script = "run.js",
        title = "$(details["question"]) | Julia Lab",
        description = "$(details["verdict"]) $summary",
        image = PAGES["/benchmarks"].image(nothing), image_alt = PAGES["/benchmarks"].image_alt,
        share_url = url, canonical = url,
        # One-off results are for sharing, not for search engines.
        robots = """<meta name="robots" content="noindex">""",
    )
end

# --- Static files ------------------------------------------------------------

function asset_response(path::AbstractString)
    s = site()
    parts = split(chopprefix(path, "/assets/"), '/'; limit = 2)
    asset = length(parts) == 2 ? get(s.assets, String(parts[2]), nothing) : nothing
    asset === nothing && return json_response(Dict("error" => "Not found"); status = 404)
    # Pages opened before a deploy may ask for the old version. They get the
    # current file, but it must not be stored under the old address.
    cache = parts[1] == s.version ? "public, max-age=31536000, immutable" : "no-store"
    return HTTP.Response(200, ["Content-Type" => asset.content_type, "Cache-Control" => cache], asset.body)
end

function icon_response(size::Int)
    result = compute(("icon", size), "image/png") do
        encode_png(render_julia(-0.123, 0.745, View(0.0, 0.0, 1.0, size, size)), PALETTE_COLORS["plum"])
    end
    return HTTP.Response(200, ["Content-Type" => "image/png", "Cache-Control" => "public, max-age=604800"], result.body)
end

function sitemap_response()
    urls = join(("  <url><loc>$(public_origin())$path</loc></url>" for path in NAV_ORDER), "\n")
    body = """<?xml version="1.0" encoding="UTF-8"?>
    <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
    $urls
    </urlset>
    """
    return HTTP.Response(200, ["Content-Type" => "application/xml; charset=utf-8", "Cache-Control" => "public, max-age=3600"], body)
end

# Simulation data and the JSON API are useless as search results. Pictures stay open.
robots_response() = text_response("User-agent: *\nDisallow: /api/\nDisallow: /sim/\n\nSitemap: $(public_origin())/sitemap.xml\n")

"Answer anything that is not the API, or `nothing` when no page matches."
function web_response(path::String, uri)
    haskey(PAGES, path) && return page_response(path, HTTP.queryparams(uri))
    startswith(path, "/assets/") && return asset_response(path)
    startswith(path, "/r/") && return shared_run_page(chopprefix(path, "/r/"))
    path in ("/favicon.png", "/favicon.ico") && return icon_response(96)
    path == "/apple-touch-icon.png" && return icon_response(180)
    path == "/sitemap.xml" && return sitemap_response()
    path == "/robots.txt" && return robots_response()
    return nothing
end
