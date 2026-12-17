import std/strformat
import std/os
import std/strutils
import std/osproc

import mailer
import common

const
    SYSTEMD_DIR = "/etc/nginx/sites-available"
    SITES_AVAILABLE = "/etc/nginx/sites-available"
    SITES_ENABLED   = "/etc/nginx/sites-enabled"
    LOG_DIR         = "/var/log/nginx"


## Generates an nginx virtual server config for a domain.
##
## Arguments:
##   - ``domain``:        server_name (and config file name).
##   - ``ssl``:           letsencrypt certificate name.
##   - ``port``:          local port the site is proxied to.
##   - ``client_max_body_mb``: max request body size in MiB.
##   - ``connect_timeout`` / ``send_timeout`` / ``read_timeout``: proxy
##     timeouts in seconds.
##   - ``keepalive_timeout``: keepalive timeout in seconds.
##   - ``hsts_max_age``:   HSTS ``max-age`` in seconds (adds the header).
##   - ``gzip_min_length``: enable gzip above this length.
##   - ``proxy_buffering_off``: emit ``proxy_buffering off`` when non-zero.
##   - ``access_log`` / ``error_log``: custom log file paths (optional).
##   - ``auth_basic_file``: path to a htpasswd file (enables basic auth).
##
## Returns ``0`` on success, ``1`` on write failure (notification is sent).
proc create_nginx*(domain, ssl: string, port: int32,
                    client_max_body_mb: int32 = 0,
                    connect_timeout: int32 = 0, send_timeout: int32 = 0, read_timeout: int32 = 0,
                    keepalive_timeout: int32 = 0,
                    hsts_max_age: int32 = 0,
                    gzip_min_length: int32 = 0,
                    proxy_buffering_off: int32 = 0,
                    access_log: string = "", error_log: string = "", auth_basic_file: string = ""): int =

    if has_forbidden_chars(domain):
        send_msg("error", "You tried to create a site with an invalid domain", "nginx/create_nginx")
        return 1

    let body_size =
        if client_max_body_mb > 0: fmt"    client_max_body_size {client_max_body_mb}m;"
        else: ""

    let keepalive =
        if keepalive_timeout > 0: fmt"    keepalive_timeout {keepalive_timeout}s;"
        else: ""

    let hsts =
        if hsts_max_age > 0:
            fmt"""    add_header Strict-Transport-Security "max-age={hsts_max_age}; includeSubDomains" always;"""
        else: ""

    let gzip =
        if gzip_min_length > 0:
            fmt"    gzip on;{'\n'}    gzip_min_length {gzip_min_length};{'\n'}    gzip_proxied any;"
        else: ""

    let access_log_line =
        if access_log.len > 0: fmt"    access_log {access_log};"
        else: ""

    let error_log_line =
        if error_log.len > 0: fmt"    error_log {error_log};"
        else: ""

    let proxy_connect =
        if connect_timeout > 0: fmt"        proxy_connect_timeout {connect_timeout}s;"
        else: ""

    let proxy_send =
        if send_timeout > 0: fmt"        proxy_send_timeout {send_timeout}s;"
        else: ""

    let proxy_read =
        if read_timeout > 0: fmt"        proxy_read_timeout {read_timeout}s;"
        else: ""

    let buffering =
        if proxy_buffering_off > 0: "        proxy_buffering off;"
        else: ""

    let auth_basic =
        if auth_basic_file.len > 0:
            fmt"        auth_basic ""Restricted"";{'\n'}        auth_basic_user_file {auth_basic_file};"
        else: ""

    let config = fmt"""
server {{
    listen 80;
    listen [::]:80;
    server_name {domain};

    return 301 https://$host$request_uri;
}}

server {{
    listen 443 ssl;
    listen [::]:443 ssl;
    http2 on;
    
    server_name {domain};

    ssl_certificate /etc/letsencrypt/live/{ssl}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/{ssl}/privkey.pem;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers on;
    ssl_ciphers HIGH:!aNULL:!MD5;

{body_size}
{keepalive}
{hsts}
{gzip}
{access_log_line}
{error_log_line}

    location / {{
        proxy_pass http://127.0.0.1:{port};
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
{proxy_connect}
{proxy_send}
{proxy_read}
{buffering}
{auth_basic}
    }}
}}
"""

    try:
        writeFile(fmt"{SYSTEMD_DIR}/{domain}", config)
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to create nginx site config", "nginx/create_nginx", e.msg)
        return 1



## Reads an nginx site config.
##
## Arguments:
##   - ``domain``: site (domain) name.
##   - ``param``:  ``"all"`` to read the whole file, or a directive key.
##
## Returns the requested content, or an empty string when the file is
## missing / the directive is not found (a notification is sent).
proc read_nginx*(domain: string, param = "all"): string =
    let filePath = fmt"{SYSTEMD_DIR}/{domain}"
    if not fileExists(filePath):
        send_msg("error", "Nginx site config not found", "nginx/read_nginx", filePath)
        return ""

    if param == "all":
        try:
            return readFile(filePath)
        except CatchableError as e:
            send_msg("error", "Failed to read nginx site config", "nginx/read_nginx", e.msg)
            return ""

    result = ""
    for line in lines(filePath):
        if line.contains(param):
            result = line.split('=', maxsplit = 1)[1]
            break

    if result.len == 0:
        send_msg("error", fmt"Directive '{param}' not found in site config", "nginx/read_nginx", filePath)
    return result



## Replaces occurrences of a value inside an nginx site config.
##
## Arguments:
##   - ``domain``:    site (domain) name.
##   - ``name``:      substring to match.
##   - ``new_value``: replacement.
##
## Returns ``0`` on success, ``1`` on failure (notification is sent).
proc update_nginx*(domain, name, new_value: string): int =
    let filePath = fmt"{SYSTEMD_DIR}/{domain}"
    if not fileExists(filePath):
        send_msg("error", "Nginx site config not found", "nginx/update_nginx", filePath)
        return 1

    try:
        var linesSeq = readFile(filePath).splitLines()
        for i in 0 ..< linesSeq.len:
            if linesSeq[i].contains(name):
                linesSeq[i] = new_value
        writeFile(filePath, linesSeq.join("\n") & "\n")
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to update nginx site config", "nginx/update_nginx", e.msg)
        return 1



## Removes an nginx site config.
##
## Arguments:
##   - ``domain``: site (domain) name.
##
## Returns ``0`` on success, ``1`` on failure (notification is sent).
proc delete_nginx*(domain: string): int =
    let filePath = fmt"{SYSTEMD_DIR}/{domain}"
    if not fileExists(filePath):
        return 0
    try:
        removeFile(filePath)
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to delete nginx site config", "nginx/delete_nginx", e.msg)
        return 1



## Validates the nginx configuration.
##
## Returns a tuple of the stripped output and the exit code (``0`` = valid).
proc test_nginx*(): tuple[output: string, code: int] =
    let (output, code) = execCmdEx("nginx -t")
    return (output.strip(), code)



## Reloads nginx after validating the config.
##
## Returns ``0`` on success, or the non-zero error code (a notification is
## sent when the reload itself fails).
proc reload_nginx*(): int =
    let (_, testCode) = test_nginx()
    if testCode != 0:
        return testCode
    let code = execCmd("systemctl reload nginx.service")
    if code != 0:
        send_msg("error", "Failed to reload nginx", "nginx/reload_nginx", $code)
    return code



## Restarts nginx after validating the config.
##
## Returns ``0`` on success, or the non-zero error code (a notification is
## sent when the restart itself fails).
proc restart_nginx*(): int =
    let (_, testCode) = test_nginx()
    if testCode != 0:
        return testCode
    let code = execCmd("systemctl restart nginx.service")
    if code != 0:
        send_msg("error", "Failed to restart nginx", "nginx/restart_nginx", $code)
    return code



## Starts the nginx service.
##
## Returns ``0`` on success, or the non-zero command exit code (a
## notification is sent on failure).
proc start_nginx*(): int =
    let code = execCmd("systemctl start nginx.service")
    if code != 0:
        send_msg("error", "Failed to start nginx", "nginx/start_nginx", $code)
    return code



## Stops the nginx service.
##
## Returns ``0`` on success, or the non-zero command exit code (a
## notification is sent on failure).
proc stop_nginx*(): int =
    let code = execCmd("systemctl stop nginx.service")
    if code != 0:
        send_msg("error", "Failed to stop nginx", "nginx/stop_nginx", $code)
    return code



## Enables (symlinks) a site and reloads nginx.
##
## Arguments:
##   - ``domain``: site (domain) name.
##
## Returns ``0`` on success, ``1`` when the source config is missing, or the
## nginx reload error code.
proc enable_site*(domain: string): int =
    let src = fmt"{SITES_AVAILABLE}/{domain}"
    let dst = fmt"{SITES_ENABLED}/{domain}"

    if not fileExists(src):
        return 1
    if not symlinkExists(dst):
        createSymlink(src, dst)

    let code = reload_nginx()
    if code != 0:
        if symlinkExists(dst):
            removeFile(dst)
    return code



## Disables (removes the symlink) a site and reloads nginx.
##
## Arguments:
##   - ``domain``: site (domain) name.
##
## Returns the ``reload_nginx`` result (``0`` = success).
proc disable_site*(domain: string): int =
    let dst = fmt"{SITES_ENABLED}/{domain}"
    if symlinkExists(dst):
        removeFile(dst)
    return reload_nginx()



## Reports whether a site is currently enabled.
##
## Arguments:
##   - ``domain``: site (domain) name.
##
## Returns ``true`` when ``sites-enabled/<domain>`` symlink exists.
proc is_site_enabled*(domain: string): bool =
    return symlinkExists(fmt"{SITES_ENABLED}/{domain}")



## Returns the last ``amount`` lines of an nginx log file.
##
## Arguments:
##   - ``kind``:   ``"access"`` for the access log, anything else for the
##     error log.
##   - ``amount``: number of lines to return.
##
## Returns the stripped log output (empty string when reading fails).
proc view_logs*(kind: string = "error", amount: int32 = 100): string =
    let file =
        if kind == "access": fmt"{LOG_DIR}/access.log"
        else: fmt"{LOG_DIR}/error.log"
    try:
        let (output, _) = execCmdEx(fmt"tail -n {amount} {quoteShell(file)}")
        return output.strip()
    except CatchableError as e:
        send_msg("error", "Failed to read nginx logs", "nginx/view_logs", e.msg)
        return ""



## Returns a short nginx status summary.
##
## Returns a multi-line string with the service state and config check.
proc view_status*(): string =
    let (state, _) = execCmdEx("systemctl is-active nginx.service")
    let (testOut, testCode) = test_nginx()
    let configState = if testCode == 0: "config OK" else: "config ERROR"
    return fmt"service: {state.strip()}{'\n'}{configState}{'\n'}{testOut}"
