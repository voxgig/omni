/// The system under test: a tiny Fibonacci library.
///
/// Every omni port ships this same library, with the same behaviour and the
/// same error messages, and tests it with the same spec file (spec/fib.json).
module Voxgig.Omni.Test.Fib

open System
open System.Collections.Generic
open Voxgig.Omni.Util

exception FibError of reason: string with
    override this.Message = this.reason

/// Validate a Fibonacci index. The spec matches on these messages.
let fibindex (value: obj) : int64 =
    let refuse reason = raise (FibError("fib: " + reason + ": " + stringify value))

    match value with
    | JNum num when num <> Math.Truncate num -> refuse "non-integer index"
    | JNum num when 0.0 > num -> refuse "negative index"
    | JNum num -> int64 num
    | _ -> refuse "not a number"

/// The nth Fibonacci number: fib(0)=0, fib(1)=1.
let fibnum (index: int64) : int64 =
    let rec step prev cur left = if 0L = left then prev else step cur (prev + cur) (left - 1L)
    step 0L 1L index

let fib (n: obj) : obj = fibnum (fibindex n)

/// The Fibonacci numbers from index start to index end, inclusive.
let fibrange (first: obj) (last: obj) : obj =
    List<obj>(seq { for index in fibindex first .. fibindex last -> box (fibnum index) })

/// The first n Fibonacci numbers.
let fibseq (n: obj) : obj =
    List<obj>(seq { for index in 0L .. fibindex n - 1L -> box (fibnum index) })

/// A description of the nth Fibonacci number. `prev` is null at index 0,
/// which exercises the runner's null handling.
let fibinfo (n: obj) : obj =
    let index = fibindex n
    let value = fibnum index
    let info = Dictionary<string, obj>()
    info["n"] <- index
    info["val"] <- value
    info["even"] <- 0L = value % 2L
    info["prev"] <- if 0L = index then null else box (fibnum (index - 1L))
    info["label"] <- "fib(" + string index + ")=" + string value
    info
