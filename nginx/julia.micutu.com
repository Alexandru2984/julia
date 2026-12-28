limit_req_zone $binary_remote_addr zone=julia_general:10m rate=120r/m;
limit_req_zone $binary_remote_addr zone=julia_benchmark_api:10m rate=12r/m;
# Job polling runs at ~2 req/s per client (pollJob in app.js), which sits right
# on top of the general limit. Give it its own, more generous bucket so a single
# active user does not trip 429 while waiting for a result.
limit_req_zone $binary_remote_addr zone=julia_jobs_poll:10m rate=240r/m;
# Dragging the map point asks for a new preview as soon as the last one arrives,
# roughly 10 per second. The app itself renders one at a time and queues at most 32.
limit_req_zone $binary_remote_addr zone=julia_render:10m rate=20r/s;
# One visitor may hold at most half of that queue, so others still get their turn.
limit_conn_zone $binary_remote_addr zone=julia_render_conn:10m;

server {
    server_name julia.micutu.com;
    include snippets/block-dotfiles.conf;


    location ^~ /.well-known/acme-challenge/ {
        root /var/www/letsencrypt;
        default_type "text/plain";
        try_files $uri =404;
    }
    # Only accept traffic that actually came through Cloudflare. $from_cloudflare_origin
    # is set in conf.d/cloudflare-origin-guard.conf from the real TCP peer. Without
    # this, anyone who learns the origin IP can hit nginx directly and bypass the
    # Cloudflare WAF, rate limiting, and bot protection (matches the other vhosts).
    set $julia_origin_allowed $from_cloudflare_origin;
    if ($julia_origin_allowed = 0) {
        return 403;
    }

    client_max_body_size 16k;

    add_header X-Frame-Options "DENY" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;
    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;
    add_header Content-Security-Policy "default-src 'self'; script-src 'self' https://analytics.micutu.com https://static.cloudflareinsights.com; style-src 'self'; img-src 'self' data:; connect-src 'self' https://analytics.micutu.com https://cloudflareinsights.com; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'; upgrade-insecure-requests" always;

    access_log /var/log/nginx/julia.micutu.com.access.log combined_private;
    access_log /var/log/nginx/vhost-access.log vhost_extended;
    error_log /var/log/nginx/julia.micutu.com.error.log;

    location /api/benchmark/ {
        limit_req zone=julia_benchmark_api burst=4 nodelay;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8095;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header CF-Connecting-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
        proxy_connect_timeout 5s;
        proxy_send_timeout 30s;
        proxy_read_timeout 30s;
    }

    # Exact match for the jobs list endpoint. Without this, the prefix location
    # below (trailing slash) makes nginx 301-redirect /api/jobs -> /api/jobs/,
    # which the app then treats as a job lookup with an empty id and 404s,
    # breaking the frontend's job list. An exact match takes precedence and is
    # proxied as-is.
    location = /api/jobs {
        limit_req zone=julia_jobs_poll burst=20 nodelay;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8095;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header CF-Connecting-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
        proxy_connect_timeout 5s;
        proxy_send_timeout 30s;
        proxy_read_timeout 30s;
    }

    location /api/jobs/ {
        limit_req zone=julia_jobs_poll burst=20 nodelay;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8095;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header CF-Connecting-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
        proxy_connect_timeout 5s;
        proxy_send_timeout 30s;
        proxy_read_timeout 30s;
    }

    location ~ ^/(render|sim)/ {
        limit_req zone=julia_render burst=60 nodelay;
        limit_conn julia_render_conn 16;
        limit_conn_status 429;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8095;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header CF-Connecting-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
        proxy_connect_timeout 5s;
        proxy_send_timeout 30s;
        proxy_read_timeout 30s;
    }

    location / {
        limit_req zone=julia_general burst=40 nodelay;
        limit_req_status 429;
        proxy_pass http://127.0.0.1:8095;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header CF-Connecting-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Connection "";
        proxy_connect_timeout 5s;
        proxy_send_timeout 30s;
        proxy_read_timeout 30s;
    }

    listen [::]:443 ssl; # managed by Certbot
    listen 443 ssl; # managed by Certbot
    ssl_certificate /etc/letsencrypt/live/julia.micutu.com/fullchain.pem; # managed by Certbot
    ssl_certificate_key /etc/letsencrypt/live/julia.micutu.com/privkey.pem; # managed by Certbot
    include /etc/letsencrypt/options-ssl-nginx.conf; # managed by Certbot
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem; # managed by Certbot
}

server {
    location / {
        return 301 https://$host$request_uri;
    }
    listen 80;
    listen [::]:80;
    server_name julia.micutu.com;

    location ^~ /.well-known/acme-challenge/ {
        root /var/www/letsencrypt;
        default_type "text/plain";
        try_files $uri =404;
    }
    # return 404 removed: it would swallow the ACME challenge
}
