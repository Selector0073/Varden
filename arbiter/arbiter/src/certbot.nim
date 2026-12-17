import std/strformat
import std/os
import std/strutils
import std/osproc
import std/times

import common
import mailer


## Directory certbot keeps its account, renewal config and live certificates in.
##
## Exposed as a ``{.strdefine.}`` so the module can be compiled against a
## throwaway directory for tests instead of the real ``/etc/letsencrypt``.
const LETSENCRYPT_DIR {.strdefine.} = "/etc/letsencrypt"


## Nginx configuration root, searched when a certificate is deleted so the
## ``# managed by Certbot`` directives that reference it can be stripped.
const NGINX_DIR {.strdefine.} = "/etc/nginx"


## Cron drop-in that renews certificates daily and reloads nginx afterwards.
const RENEW_CRON_FILE {.strdefine.} = "/etc/cron.d/certbot-renew"


## Base directory the pre-delete copies of nginx configs are written to.
const BACKUP_DIR {.strdefine.} = "/var/backups"

const CERTBOT = "certbot"



## Runs certbot and captures its output.
##
## Arguments:
##   - ``args``: certbot arguments, one element per argv entry.
##
## Returns a tuple of the combined output and the exit code.
proc run_certbot(args: openArray[string]): tuple[output: string, code: int] =
    let cmd = quoteShellCommand(@[CERTBOT] & @args)
    try:
        let (output, code) = execCmdEx(cmd)
        return (output, code)
    except CatchableError as e:
        send_msg("error", "Failed to run certbot", "certbot/run_certbot", e.msg)
        return ("", 1)



## Registers a Let's Encrypt account and writes the shared ``cli.ini``.
##
## Arguments:
##   - ``email``: account contact address (also persisted for renewals).
##
## Returns ``0`` on success, ``1`` on failure (a notification is sent).
proc register_ssl*(email: string): int =
    if email.len == 0 or '@' notin email:
        send_msg("error", "You tried to register SSL with an invalid email", "certbot/register_ssl", email)
        return 1

    let (regOut, regCode) = run_certbot(["--non-interactive", "register",
                                         "--agree-tos", "-m", email,
                                         "--no-eff-email"])
    if regCode != 0:
        send_msg("error", "Certbot registration failed", "certbot/register_ssl", regOut.strip())
        return 1

    let iniPath = fmt"{LETSENCRYPT_DIR}/cli.ini"
    let ini = fmt"""authenticator = nginx
installer = nginx
agree-tos = true
email = {email}
no-eff-email = true
"""
    try:
        createDir(LETSENCRYPT_DIR)
        writeFile(iniPath, ini)
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to write certbot cli.ini", "certbot/register_ssl", e.msg)
        return 1



## Builds the ``-d <domain>`` argument list for a primary domain plus aliases.
##
## Arguments:
##   - ``domain``:  primary domain.
##   - ``aliases``: additional names (e.g. ``www.example.com``).
##
## Returns the flattened argument sequence.
proc domainArgs(domain: string, aliases: openArray[string]): seq[string] =
    result = @["-d", domain]
    for alias in aliases:
        if alias.len > 0:
            result.add "-d"
            result.add alias



## Requests a certificate for ``domain`` and its aliases.
##
## Arguments:
##   - ``domain``:  primary domain (required).
##   - ``aliases``: additional domains (optional).
##   - ``staging``: when true the staging CA is used, so a test run cannot
##     consume the production rate limit.
##
## Returns ``0`` on success, ``1`` on failure (a notification is sent).
proc create_ssl*(domain: string, aliases: openArray[string],
                 staging = false): int =
    if has_forbidden_chars(domain):
        send_msg("error", "You tried to create a certificate with an invalid domain", "certbot/create_ssl")
        return 1

    for alias in aliases:
        if alias.len > 0 and has_forbidden_chars(alias):
            send_msg("error", "You tried to create a certificate with an invalid alias", "certbot/create_ssl", alias)
            return 1

    var args = @["--nginx", "--non-interactive"]
    args.add domainArgs(domain, aliases)
    if staging:
        args.add "--staging"

    let (output, code) = run_certbot(args)
    if code != 0:
        send_msg("error", fmt"Cannot issue a certificate for {domain}", "certbot/create_ssl", output.strip())
        return 1
    return 0



## Requests a staging certificate, for verifying the nginx integration.
##
## Arguments:
##   - ``domain``:  primary domain (required).
##   - ``aliases``: additional domains (optional).
##
## Returns ``0`` on success, ``1`` on failure (a notification is sent).
proc test_create_ssl*(domain: string, aliases: openArray[string]): int =
    create_ssl(domain, aliases, staging = true)



## Reads certificate details, optionally for a single certificate name.
##
## Arguments:
##   - ``domain``: certificate name; empty lists every certificate.
##
## Returns the ``certbot certificates`` output followed, when the live
## certificate exists, by its expiry date.
proc read_ssl*(domain = ""): string =
    var args = @["certificates"]
    if domain.len > 0:
        if has_forbidden_chars(domain):
            send_msg("error", "You tried to read a certificate with an invalid name", "certbot/read_ssl")
            return ""
        args.add "--cert-name"
        args.add domain

    let (output, _) = run_certbot(args)
    result = output.strip()
    if result.len == 0:
        send_msg("error", "Cannot read certificates", "certbot/read_ssl", domain)
        return ""

    if domain.len == 0:
        return

    let cert = fmt"{LETSENCRYPT_DIR}/live/{domain}/cert.pem"
    if fileExists(cert):
        try:
            let (endDate, code) = execCmdEx(fmt"openssl x509 -enddate -noout -in {quoteShell(cert)}")
            if code == 0:
                result.add "\nValid until: " & endDate.strip().split('=')[^1]
        except CatchableError as e:
            send_msg("error", "Cannot read certificate expiry", "certbot/read_ssl", e.msg)



## Renews certificates through certbot and reloads nginx afterwards.
##
## Arguments:
##   - ``domain``: certificate name; empty renews every certificate.
##   - ``force``:  when true passes ``--force-renewal``.
##
## Returns ``0`` on success, ``1`` on failure (a notification is sent).
proc update_ssl*(domain = "", force = false): int =
    if domain.len > 0 and has_forbidden_chars(domain):
        send_msg("error", "You tried to renew a certificate with an invalid name", "certbot/update_ssl")
        return 1

    var args = @["renew", "--non-interactive",
                 "--deploy-hook", "systemctl reload nginx"]
    if domain.len > 0:
        args.add "--cert-name"
        args.add domain
    if force:
        args.add "--force-renewal"

    let (output, code) = run_certbot(args)
    if code != 0:
        send_msg("error", "Certificate renewal failed", "certbot/update_ssl", output.strip())
        return 1
    return 0



## Lists the nginx config files that reference a certificate.
##
## Arguments:
##   - ``domain``: certificate name whose ``live`` path is searched for.
##
## Returns the matching absolute paths (empty when nothing references it).
proc find_site_configs(domain: string): seq[string] =
    let pattern = fmt"{LETSENCRYPT_DIR}/live/{domain}/"
    try:
        let (output, _) = execCmdEx(fmt"grep -rl -- {quoteShell(pattern)} {quoteShell(NGINX_DIR)} 2>/dev/null || true")
        for line in output.splitLines:
            let path = line.strip
            if path.len > 0:
                result.add path
    except CatchableError as e:
        send_msg("error", "Failed to scan nginx configuration", "certbot/delete_ssl", e.msg)



## Checks the nginx configuration after stripping certbot directives.
##
## Returns ``0`` when ``nginx -t`` succeeds, its non-zero exit code otherwise.
proc test_nginx_config(): int =
    try:
        let (output, code) = execCmdEx("nginx -t")
        if code != 0:
            stderr.writeLine(output.strip())
        return code
    except CatchableError as e:
        send_msg("error", "Failed to validate nginx configuration", "certbot/delete_ssl", e.msg)
        return 1



## Installs the daily renewal cron drop-in.
##
## Returns ``0`` on success, ``1`` when the file can not be written.
proc install_renew_cron(): int =
    let entry = "0 3 * * * root certbot renew --quiet --deploy-hook 'systemctl reload nginx'\n"
    try:
        writeFile(RENEW_CRON_FILE, entry)
        return 0
    except CatchableError as e:
        send_msg("error", "Failed to install the certbot renewal cron entry", "certbot/delete_ssl", e.msg)
        return 1



## Deletes a certificate, stripping its nginx directives first.
##
## The site configs that reference the certificate are copied into a timestamped
## backup directory and every ``# managed by Certbot`` line is removed. If nginx
## then rejects the configuration the originals are restored, so a delete can
## never leave the web server unable to start.
##
## Arguments:
##   - ``domain``: certificate name (required).
##   - ``note``:   optional pre-computed summary appended to the result.
##
## Returns ``0`` on success, ``1`` on failure (a notification is sent).
proc delete_ssl*(domain: string, note = ""): int =
    if has_forbidden_chars(domain):
        send_msg("error", "You tried to delete a certificate with an invalid name", "certbot/delete_ssl")
        return 1

    let stamp = now().utc.format("yyyyMMddHHmmss")
    let backupDir = fmt"{BACKUP_DIR}/nginx-ssl-{stamp}"
    let files = find_site_configs(domain)

    var saved: seq[tuple[source, backup: string]] = @[]

    if files.len > 0:
        try:
            createDir(backupDir)
        except CatchableError as e:
            send_msg("error", "Failed to create the nginx config backup", "certbot/delete_ssl", e.msg)
            return 1

        for f in files:
            #* Flatten the path so every backup lands directly in backupDir.
            let backup = fmt"{backupDir}/{f.replace('/', '_')}"
            try:
                copyFile(f, backup)
            except CatchableError as e:
                send_msg("error", "Failed to back up an nginx config", "certbot/delete_ssl", e.msg)
                return 1
            saved.add (f, backup)

            try:
                var kept: seq[string] = @[]
                for line in lines(f):
                    if line.contains("# managed by Certbot"):
                        continue
                    kept.add line
                writeFile(f, kept.join("\n") & "\n")
            except CatchableError as e:
                send_msg("error", "Failed to strip certbot directives", "certbot/delete_ssl", e.msg)
                return 1

        if test_nginx_config() != 0:
            #* Roll back so the surviving configuration is the last one nginx
            #* accepted, not a half-edited one.
            for item in saved:
                try:
                    copyFile(item.backup, item.source)
                except CatchableError as e:
                    send_msg("error", "Rollback of an nginx config failed", "certbot/delete_ssl", e.msg)
            send_msg("error", fmt"nginx rejected the configuration, rolled back from {backupDir}",
                     "certbot/delete_ssl")
            return 1

    let (output, code) = run_certbot(["delete", "--cert-name", domain,
                                      "--non-interactive"])
    if code != 0:
        send_msg("error", fmt"Cannot delete the certificate for {domain}", "certbot/delete_ssl", output.strip())
        return 1

    try:
        let reloadCode = execCmd("systemctl reload nginx")
        if reloadCode != 0:
            send_msg("error", "nginx reload failed after the certificate was deleted", "certbot/delete_ssl")
    except CatchableError as e:
        send_msg("error", "Cannot reload nginx", "certbot/delete_ssl", e.msg)

    discard install_renew_cron()
    if note.len > 0:
        stdout.writeLine(note)
    return 0
