;; RUN: clojure -M:test -m voxgig.omni.test.main
;;
;; Live-object safety. A persistent map or vector cannot hold itself, so a
;; cyclic value cannot reach jsonstr or match here; what remains is errify
;; meeting an error-shaped map, and jsonstr rendering a shared value in full.

(ns voxgig.omni.test.live
  (:require [voxgig.omni.runner :as runner]
            [voxgig.omni.util :as u]))

(defn- same [want got]
  (when (not= want got)
    (throw (IllegalStateException. (str "omni: expected " want ", got " got)))))

(defn- errifymap []
  (let [out (runner/errify (array-map "name" "HttpError" "message" "not found" "status" 404))]
    (same "HttpError" (get out "name"))
    (same "not found" (get out "message"))
    (same 404 (get out "status"))
    (same "not found" (runner/errmessage (array-map "message" "not found")))))

(defn- errifyplain []
  (let [err (runner/errify (IllegalArgumentException. "bad input"))]
    (same "IllegalArgumentException" (get err "name"))
    (same "bad input" (get err "message"))))

(defn- shared []
  (let [val (array-map "a" 1.0)]
    (same "{\"x\":{\"a\":1},\"y\":{\"a\":1}}" (u/jsonstr (array-map "x" val "y" val)))
    (same "[{\"a\":1},{\"a\":1}]" (u/jsonstr [val val]))))

(defn cases []
  [["live errify keeps an error-shaped map" errifymap]
   ["live errify is unchanged for an exception" errifyplain]
   ["live jsonstr renders a shared value in full" shared]])
