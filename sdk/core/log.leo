# core.log — structured leveled logging, written in Leonardo.
#
# Complements the bare io.console with what every real system needs on
# top: a level filter (DEBUG < INFO < WARN < ERROR, numerically), a
# timestamp (via core.datetime.now().format_iso8601()), and a named
# source per line — `[2024-01-15T12:30:45.500Z] [INFO] [myapp] message`.
# WARN/ERROR go to stderr (io.console.eprintln), everything else to
# stdout — the same split io.console itself already exposes.
#
# Level constants are plain functions (level_debug()/level_info()/...)
# rather than module consts — mirrors core.math's pi()/e() accessor
# pattern, since cross-module consts aren't resolvable the way a
# same-module const is (see core.math's own header for the established
# reasoning).
#
# Build one via Logger(min_level: core.log.level_info(), name: "myapp").
module core.log

import core.datetime
import io.console

public sync fn level_debug() -> Int
    return 0

public sync fn level_info() -> Int
    return 1

public sync fn level_warn() -> Int
    return 2

public sync fn level_error() -> Int
    return 3

public interface Logger
    Int:    min_level
    String: name

    public sync fn debug(msg: String) -> ()
        return emit(0, msg)

    public sync fn info(msg: String) -> ()
        return emit(1, msg)

    public sync fn warn(msg: String) -> ()
        return emit(2, msg)

    public sync fn error(msg: String) -> ()
        return emit(3, msg)

    sync fn emit(level: Int, msg: String) -> ()
        match level < min_level
            true  => return ()
            false => ()
        String: line = "[" + core.datetime.now().format_iso8601() + "] [" + level_name(level) + "] [" + name + "] " + msg
        return when
            level >= 2 => io.console.eprintln(line)
            _ => io.console.println(line)

sync fn level_name(level: Int) -> String
    match level
        0 => "DEBUG"
        1 => "INFO"
        2 => "WARN"
        3 => "ERROR"
        _ => "UNKNOWN"
