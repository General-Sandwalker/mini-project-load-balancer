# Reverse Proxy and Load Balancing with Nginx, Apache and Docker

## Technical Report

---

## 1. Context and Objectives

Modern web architectures rarely rely on a single server to serve all client requests. As traffic grows, a single server becomes a bottleneck and a single point of failure. The objective of this project is to design and deploy a small but complete architecture in which an **Nginx** reverse proxy receives all client traffic and distributes it across two **Apache HTTP Server** backends, with **SSL/TLS** termination handled at the proxy.

The specific goals are:

1. Deploy three containers with Docker Compose using only official images and volume mounts (no custom Dockerfiles).
2. Hide the backend servers behind a reverse proxy so that clients only ever communicate with Nginx.
3. Distribute incoming requests between two Apache servers using load balancing.
4. Enforce HTTPS by redirecting all HTTP traffic and terminating SSL at Nginx.
5. Verify the behaviour empirically through a documented test plan covering redirection, load distribution, failover and certificate validity.

The project is intentionally minimal so that each architectural component can be observed and understood in isolation, while still reflecting patterns used in production environments.

---

## 2. Technologies Used

### Reverse Proxy

A reverse proxy is a server that sits **in front of** one or more backend servers and forwards client requests to them. Unlike a forward proxy (which acts on behalf of clients), a reverse proxy acts on behalf of servers. From the client's perspective, the proxy *is* the origin server: the client never learns the identity or address of the backend that actually produced the response. Benefits include hiding backend infrastructure, centralized SSL termination, caching, compression, and the ability to distribute traffic.

### Load Balancing

Load balancing is the process of spreading incoming requests across multiple backend servers. It improves availability (if one server fails, others can continue serving), increases throughput, and allows horizontal scaling. The load balancer chooses a backend according to a scheduling algorithm such as Round Robin, Least Connections or IP Hash (see Section 5).

### Nginx

Nginx is a high-performance web server that also functions as a reverse proxy, load balancer and mail proxy. Its event-driven, asynchronous architecture allows it to handle many concurrent connections with low memory usage. In this project Nginx is the **single entry point** for all clients: it terminates TLS on port 443, redirects HTTP on port 80, and proxies requests to the Apache upstream group.

### Apache HTTP Server

Apache (`httpd`) is a widely used, mature web server. In this project two independent Apache containers (`apache1` and `apache2`) act as the backend application servers. Each serves a distinct static page that identifies which server handled the request, making load balancing directly observable.

### Docker and Docker Compose

Docker packages applications and their dependencies into portable containers. Docker Compose defines and runs multi-container applications from a single YAML file. Using official `nginx` and `httpd` images keeps the setup reproducible and avoids maintaining custom Dockerfiles; configuration and content are injected through **bind mounts**, so changes on the host are immediately visible inside the containers.

---

## 3. Architecture Design

The architecture consists of three containers on a single user-defined bridge network:

```
                       +-----------------------------------+
   Client  --HTTPS----> |  Nginx (reverse proxy / LB)       |
           443          |  ports 80:80, 443:443 published   |
                       +-----------------+-----------------+
                                         | app_network
                        +----------------+----------------+
                        |                                 |
                +-------v--------+              +----------v------+
                |   apache1:80   |              |   apache2:80    |
                | (httpd, no     |              | (httpd, no      |
                |  host ports)   |              |  host ports)    |
                +----------------+              +-----------------+
```

**Request flow**

1. The client sends a request to `http://localhost/` or `https://localhost/`.
2. Nginx is the only container that publishes ports to the host (`80` and `443`).
3. HTTP requests on port 80 receive a `301` redirect to the equivalent HTTPS URL.
4. HTTPS requests on port 443 are decrypted by Nginx (SSL termination).
5. Nginx selects a backend from the `upstream backend` group and forwards the request over plain HTTP on the internal `app_network`, adding the `Host`, `X-Real-IP`, `X-Forwarded-For` and `X-Forwarded-Proto` headers.
6. The chosen Apache server returns its identification page; Nginx relays the response to the client.

The Apache containers expose **no ports to the host**. They are reachable only by container name (`apache1`, `apache2`) through Docker's embedded DNS on the custom bridge network. This limits the attack surface and enforces that all traffic passes through the proxy.

---

## 4. Implementation & Configuration

### 4.1 Project structure

```
.
├── docker-compose.yml          # Service, network, volume and port definitions
├── generate_ssl.sh             # Creates nginx/ssl/cert.pem and key.pem
├── nginx/
│   ├── nginx.conf              # Main Nginx configuration
│   └── conf.d/
│       └── default.conf        # Upstream, HTTP redirect and HTTPS server blocks
├── apache1/html/index.html     # Backend 1 identification page
├── apache2/html/index.html     # Backend 2 identification page
└── REPORT.md                   # This document
```

### 4.2 Docker Compose setup

`docker-compose.yml` defines a custom bridge network named `app_network` and three services:

- **`apache1` and `apache2`** use the official `httpd:latest` image. Their local `html` directories are bind-mounted to `/usr/local/apache2/htdocs/`, which is Apache's default document root. No `ports` are published, so they are invisible from the host; they join `app_network` and are resolvable by their service names.
- **`nginx`** uses the official `nginx:latest` image. It publishes `80:80` and `443:443`. Three volumes are mounted: `./nginx/nginx.conf` to `/etc/nginx/nginx.conf`, `./nginx/conf.d` to `/etc/nginx/conf.d`, and `./nginx/ssl` to `/etc/nginx/ssl` **read-only** (the certificate and key never need to be written by the container). `depends_on` ensures Apache containers are started before Nginx.

Because the Apache service names match the hostnames used in the upstream block (`apache1:80`, `apache2:80`), Docker's internal DNS resolves them automatically.

### 4.3 Nginx reverse proxy and load balancer

The main `nginx.conf` sets worker processes, connection limits and logging, and includes every `*.conf` file from `/etc/nginx/conf.d/`.

`default.conf` contains three logical sections:

1. **`upstream backend`** — declares the two backend servers, `apache1:80` and `apache2:80`. With no algorithm directive, the default **Round Robin** scheduling is used.
2. **HTTP server (`listen 80`)** — uses `return 301 https://$host$request_uri;` to permanently redirect all plaintext traffic to HTTPS, preserving the requested host and path.
3. **HTTPS server (`listen 443 ssl`)** — points to the certificate and key, limits protocols to TLS 1.2/1.3, and proxies `/` to the upstream. Standard forwarding headers are set so the backend can see the original client rather than only the proxy's IP.

### 4.4 SSL/TLS setup

`generate_ssl.sh` creates the `nginx/ssl/` directory and uses `openssl req -x509` to generate a 2048-bit RSA private key and a self-signed X.509 certificate valid for 365 days with `CN=localhost`. The key is created with `-nodes` (no passphrase) so Nginx can start unattended. Permissions are tightened to `600` for the key and `644` for the certificate. The script must be run once before starting the containers:

```bash
chmod +x generate_ssl.sh
./generate_ssl.sh
```

Because the certificate is self-signed and not issued by a trusted Certificate Authority, browsers will display a warning and command-line tools require the `-k` (insecure) flag during testing. This is acceptable for a lab environment; production deployments should use a CA-signed certificate (for example via Let's Encrypt).

---

## 5. Load Balancing Algorithms

Nginx supports several scheduling algorithms for an `upstream` group:

### Round Robin (default)

Requests are distributed sequentially and evenly across the listed servers in the order they appear. It is the simplest algorithm, requires no configuration, and assumes backends have roughly equal capacity. In `default.conf` this is the active behaviour because no algorithm directive is present:

```nginx
upstream backend {
    server apache1:80;
    server apache2:80;
}
```

### Least Connections (`least_conn`)

Each new request is sent to the backend with the **fewest active connections**. This adapts to requests of varying duration and is useful when some requests are long-lived (e.g. streaming or long polling). To enable it, add inside the `upstream` block:

```nginx
least_conn;
```

### IP Hash (`ip_hash`)

The client's IP address is hashed to determine a fixed backend, so a given client always reaches the same server. This provides basic **session affinity** (sticky sessions) for applications that store state locally. To enable it, add inside the `upstream` block:

```nginx
ip_hash;
```

`least_conn` and `ip_hash` are mutually exclusive; uncomment only one of them. After any configuration change, reload Nginx with `docker exec nginx nginx -s reload` (or recreate the container).

**Default used in this project:** Round Robin, chosen for its simplicity and predictable, easily verifiable alternation between the two servers.

---

## 6. SSL/TLS Security

### The private key

The private key (`key.pem`) is a secret, mathematically related to the certificate. It is used by the server to decrypt the pre-master secret sent by the client and to prove ownership of the certificate. Because anyone holding the key can impersonate the server, it is stored with permission `600` and mounted read-only into the container. It must never be shared or committed to a repository.

### The certificate

The certificate (`cert.pem`) is public. It binds the server's public key to an identity (here `CN=localhost`) and is signed — in this lab by the server itself (self-signed), in production by a trusted Certificate Authority. The client uses the certificate to obtain the public key needed for the handshake and, when the CA is trusted, to verify the server's identity.

### The HTTPS handshake (TLS 1.2/1.3, simplified)

1. **Client Hello** — the client proposes supported TLS versions and cipher suites.
2. **Server Hello** — the server selects a version/cipher and sends its certificate.
3. **Authentication and key exchange** — the client validates the certificate chain (or, in this lab, the user accepts the self-signed exception) and uses the public key in the certificate to securely exchange a shared secret.
4. **Finished** — both sides confirm the handshake and switch to symmetric encryption for the session.
5. All subsequent HTTP traffic (including the proxied request to Apache) is encrypted between client and Nginx. Note that the internal hop from Nginx to Apache uses plain HTTP on the isolated Docker network; this is common practice known as **SSL termination** at the proxy.

---

## 7. Test Plan & Validation

All commands are run from the project root. Start the stack first:

```bash
chmod +x generate_ssl.sh
./generate_ssl.sh
docker compose up -d
docker compose ps          # confirm all three containers are "Up"
```

### 7.1 HTTP to HTTPS redirection

Send a plaintext request and inspect the status code and `Location` header:

```bash
curl -I http://localhost/
```

Expected: **`HTTP/1.1 301 Moved Permanently`** and a header such as
`Location: https://localhost/`.

Follow the redirect (the `-k` flag ignores the self-signed certificate warning):

```bash
curl -kL -o /dev/null -w '%{http_code} %{url_effective}\n' http://localhost/
```

Expected: `200 https://localhost/`.

In a browser, visiting `http://localhost/` should automatically land on `https://localhost/` (after accepting the certificate warning).

### 7.2 Load balancing (Round Robin)

Issue several requests and extract the identifying text from each response:

```bash
for i in $(seq 1 10); do
    curl -sk https://localhost/ | grep -o 'Response from Apache Server [12]'
done
```

Expected: alternating lines of `Response from Apache Server 1` and `Response from Apache Server 2`, demonstrating Round Robin distribution.

For a more compact statistical view:

```bash
for i in $(seq 1 10); do curl -sk https://localhost/ | grep -o 'Server [12]'; done | sort | uniq -c
```

Expected: approximately `5 Server 1` and `5 Server 2`.

A browser can also be used: open `https://localhost/`, accept the certificate, and refresh repeatedly; the page title/colour should alternate between the two servers.

### 7.3 Failover

Stop one backend and verify that traffic continues to be served by the remaining one:

```bash
docker stop apache1
for i in $(seq 1 6); do
    curl -sk https://localhost/ | grep -o 'Response from Apache Server [12]'
done
```

Expected: every response comes from **Apache Server 2**; no errors are returned. Nginx detects the connection failure and retries the next server in the upstream group.

To test the opposite direction and then restore full operation:

```bash
docker start apache1
docker stop apache2
curl -sk https://localhost/ | grep -o 'Response from Apache Server [12]'   # Server 1
docker start apache2
curl -sk https://localhost/ | grep -o 'Response from Apache Server [12]'   # alternation resumes
```

### 7.4 SSL certificate validity

Inspect the certificate presented by the server:

```bash
openssl s_client -connect localhost:443 -servername localhost </dev/null 2>/dev/null \
    | openssl x509 -noout -subject -dates -issuer
```

Expected: subject `CN = localhost`, an `issuer` equal to the subject (self-signed), and valid `notBefore`/`notAfter` dates covering today.

Verify the TLS version and cipher in use:

```bash
curl -kv https://localhost/ 2>&1 | grep -E 'SSL connection|subject:|issuer:'
```

Expected: a TLSv1.2 or TLSv1.3 connection with the self-signed `CN=localhost` certificate. Without `-k`, curl reports that the certificate cannot be authenticated (expected for a self-signed certificate):

```bash
curl -v https://localhost/     # expected: "self-signed certificate" warning
```

### 7.5 General checks

```bash
docker compose logs nginx      # no "emerg"/"error" entries, config loads cleanly
nginx -t                       # inside container: docker exec nginx nginx -t
```

Expected: `syntax is ok` and `test is successful`.

---

## Conclusion

The deployed architecture successfully fulfils the assignment objectives: Nginx acts as the sole public entry point, redirects HTTP to HTTPS, terminates TLS with a self-signed certificate, and load balances requests across two hidden Apache backends using Round Robin. The documented tests confirm redirection, alternating responses, continued service during backend failure, and correct certificate deployment. The configuration is intentionally simple and fully reproducible with official Docker images and bind mounts, and can be extended with other algorithms, real CA certificates, or additional backends with minimal changes.
