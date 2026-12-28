import std/strformat
import std/os
import std/osproc
import std/times
import db_connector/db_sqlite

import conf
import std/strutils
import std/json

import mailer
import common


let HOME = getEnv("HOME")
const DB_NAME = "db.db"
const APP_NAME {.strdefine.} = "varden"
const DAY_IN_SECONDS = 24 * 60 * 60

let db_file_path = fmt"{HOME}/.config/{APP_NAME}/{DB_NAME}"

const CREATE_TABLE_SQL = sql"""
    CREATE TABLE IF NOT EXISTS metrics (
        id       INTEGER PRIMARY KEY AUTOINCREMENT,
        name     TEXT    NOT NULL,
        cpu      TEXT    NOT NULL,
        ram      TEXT    NOT NULL,
        drive    TEXT    NOT NULL,
        time     INTEGER NOT NULL
    );"""



proc open_db(): DbConn =
    result = open(db_file_path, "", "", "")
    result.exec(CREATE_TABLE_SQL)



proc save_data(process_name, process_cpu, process_ram: string, process_time: DateTime) =
    if has_forbidden_chars(process_name):
        send_msg("error", "You tried to enter an invalid name.", "metric/save_data")
        raise newException(ValueError, "You tried to enter an invalid name.")
    let db = open_db()
    defer: db.close()
    db.exec(sql"INSERT INTO metrics (name, cpu, ram, time) VALUES (?, ?, ?, ?);",
            $process_name, process_cpu, process_ram, $process_time)



proc get_cpu_usage(process_name: string): string =
    if has_forbidden_chars(process_name):
        send_msg("error", "You tried to enter an invalid name.", "metric/get_cpu_usage")
        raise newException(ValueError, "You tried to enter an invalid name.")
    let cmd = "ps -C \"" & process_name & "\" -o %cpu= | awk -v n=\"$(nproc)\" '{sum += $1} END {printf \"%.2f%%\\n\", sum/n}'"
    let (output, exitCode) = execCmdEx(cmd)
    if exitCode != 0:
        send_msg("error", "Error executing ps/awk pipeline (exit code: " & $exitCode & "): " & output.strip(), "metric/get_cpu_usage")
        raise newException(ValueError, "Error executing ps/awk pipeline (exit code: " & $exitCode & "): " & output.strip())
    return output.strip()



proc get_ram_usage(process_name: string): string =
    if has_forbidden_chars(process_name):
        send_msg("error", "You tried to enter an invalid name.", "metric/get_ram_usage")
        raise newException(ValueError, "You tried to enter an invalid name.")
    let cmd = "ps -C \"" & process_name & "\" -o rss= | awk '{sum += $1} END {printf \"%.2f МБ\\n\", sum/1024}'"
    let (output, exitCode) = execCmdEx(cmd)
    if exitCode != 0:
        send_msg("error", "Error executing ps/awk pipeline (exit code: " & $exitCode & "): " & output.strip(), "metric/get_ram_usage")
        raise newException(ValueError, "Error executing ps/awk pipeline (exit code: " & $exitCode & "): " & output.strip())
    return output.strip()



proc clear_data(max_age: Duration) =
    let db = open_db()
    defer: db.close()

    let cutoff_time: int64 = (getTime() - max_age).toUnix()
    db.exec(sql"DELETE FROM metrics WHERE time < ?;", cutoff_time)



## Returns stored metrics for a process as JSON, ready for charting.
##
## Arguments:
##   - ``process_name``: process to look up.
##
## Returns a JSON object: ``{"name": "...", "count": n, "metrics": [{"cpu", "ram", "drive", "time"}, ...]}``
## Metrics are ordered by time ascending (oldest first).
proc get_data*(process_name: string): JsonNode =
    if has_forbidden_chars(process_name):
        send_msg("error", "You tried to enter an invalid name.", "metric/get_data")
        raise newException(ValueError, "You tried to enter an invalid name.")

    let db = open_db()
    defer: db.close()

    var metrics = newJArray()
    for row in db.fastRows(
        sql"SELECT cpu, ram, drive, time FROM metrics WHERE name = ? ORDER BY time ASC;",
        process_name
    ):
        metrics.add(%*{
            "cpu":   row[0],
            "ram":   row[1],
            "drive": row[2],
            "time":  row[3]
        })

    result = %*{
        "name":    process_name,
        "count":   metrics.len,
        "metrics": metrics
    }



#* ---



when isMainModule:
    let processes_list = get_processes()
    for process in processes_list:
        var process_cpu = get_cpu_usage(process)
        var process_ram = get_ram_usage(process)

        save_data(process, process_cpu, process_ram, now().utc())

    let
        max_age_sec = parseInt(read_conf("metric_max_age_sec"))
        last_clean = parseFloat(read_conf("last_metric_clean"))
        now_time = epochTime()

    if now_time - last_clean >= DAY_IN_SECONDS:
        clear_data(initDuration(seconds = max_age_sec))
        update_conf("last_metric_clean", $now_time)
