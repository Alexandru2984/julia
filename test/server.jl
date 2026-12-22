# The other HTTP tests call the app directly. These go through a real socket,
# where request framing, limits and keep-alive are decided by the server.

using Sockets

function exchange(port, raw; wait = 3)
    socket = connect(Sockets.localhost, port)
    try
        write(socket, raw)
        timer = Timer(_ -> close(socket), wait)
        reply = try
            String(read(socket))
        catch
            ""
        end
        close(timer)
        return reply
    finally
        close(socket)
    end
end

status_lines(reply) = [m[1] for m in eachmatch(r"HTTP/1\.1 (\d{3})", reply)]

@testset "server: real connections" begin
    with_fresh_db() do
        server = JSBL.start_server(0)
        port = HTTP.port(server)
        post = "POST /api/benchmark/matrix HTTP/1.1\r\nHost: x\r\nConnection: close\r\n"
        hidden = "GET /health HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        try
            @testset "ordinary requests" begin
                ok = exchange(port, "GET /health HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
                @test status_lines(ok) == ["200"]
                @test occursin("\"status\":\"ok\"", ok)

                both = exchange(port, "GET /health HTTP/1.1\r\nHost: x\r\n\r\n" * hidden)
                @test status_lines(both) == ["200", "200"]

                json = "{\"n\": \"many\"}"
                bad = exchange(port, post * "Content-Length: $(length(json))\r\n\r\n" * json)
                @test status_lines(bad) == ["400"]
            end

            @testset "HEAD mirrors GET without a body" begin
                field(name, reply) = match(Regex("^$name: (.*?)\\r?\$", "im"), reply)[1]
                for path in ("/", "/render/heat.png", "/nope")
                    get, head = (exchange(port, "$method $path HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n") for method in ("GET", "HEAD"))
                    @test status_lines(head)[1] == status_lines(get)[1]
                    @test endswith(head, "\r\n\r\n")
                    @test field("Content-Length", head) == field("Content-Length", get)
                    @test field("Content-Type", head) == field("Content-Type", get)
                end
            end

            @testset "limits" begin
                big = "x"^(JSBL.MAX_BODY_BYTES + 1)
                @test status_lines(exchange(port, post * "Content-Length: $(length(big))\r\n\r\n" * big)) == ["413"]
                @test status_lines(exchange(port, "GET /health HTTP/1.1\r\nHost: x\r\nX-Big: $("a"^40_000)\r\n\r\n")) == ["431"]
            end

            # A proxy and an app that disagree about where a request ends let one
            # visitor's bytes become the start of another visitor's request.
            @testset "ambiguous framing never yields a second request" begin
                for raw in (
                    post * "Content-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n" * hidden,
                    post * "Transfer-Encoding: chunked\r\n\r\n+0\r\n\r\n" * hidden,
                    post * "Transfer-Encoding: chunked\r\n\r\n0x0\r\n\r\n" * hidden,
                    post * "Content-Length: 0\r\nContent-Length: 5\r\n\r\n" * hidden,
                )
                    reply = replace(raw, "Connection: close\r\n" => ""; count = 1) |> r -> exchange(port, r)
                    @test length(status_lines(reply)) <= 1
                    @test !occursin("\"status\":\"ok\"", reply)
                end
            end

            @testset "cleartext HTTP/2 is off" begin
                @test !occursin("HTTP/2", exchange(port, "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"; wait = 1))
            end
        finally
            HTTP.forceclose(server)
        end
    end
end
