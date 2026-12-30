;; Omni internal JSON utilities.
;;
;; Self-contained by design: the omni runner must be able to test *any*
;; library, including libraries that provide these same operations.

(ns voxgig.omni.util
  (:require [clojure.string :as string])
  (:import [java.math BigDecimal MathContext RoundingMode]))

(def NULLMARK "__NULL__")     ;; Value is JSON null.
(def UNDEFMARK "__UNDEF__")   ;; Value is not present.
(def EXISTSMARK "__EXISTS__") ;; Value exists (not undefined).

;; Clojure has nil for null, so absence needs its own marker.
(def ABSENT ::absent)

(defn isabsent [val] (= ABSENT val))

(defn ismap [val] (map? val))

(defn islist [val] (vector? val))

(defn isnode [val] (or (ismap val) (islist val)))

;; A JSON number? Booleans are not numbers.
(defn isnum [val] (and (number? val) (not (boolean? val))))

(defn isstr [val] (string? val))

(defn isnone [val] (or (nil? val) (isabsent val)))

;; Deep copy a JSON value (Clojure values are immutable).
(defn clone [val] val)

;; Read a value by path. Returns ABSENT when any step is missing.
(defn getpath [val path]
  (reduce
   (fn [current part]
     (cond
       (islist current)
       (let [index (try (Integer/parseInt (str part)) (catch NumberFormatException _ nil))]
         (if (and index (<= 0 index) (< index (count current)))
           (nth current index)
           (reduced ABSENT)))

       (ismap current)
       (if (contains? current (str part))
         (get current (str part))
         (reduced ABSENT))

       :else (reduced ABSENT)))
   val
   path))

;; Depth-first walk: children first, then the containing node.
(defn walk
  ([val apply-fn] (walk val apply-fn []))
  ([val apply-fn path]
   (let [next (cond
                (islist val)
                (vec (map-indexed (fn [index entry] (walk entry apply-fn (conj path (str index))))
                                  val))

                (ismap val)
                (reduce-kv (fn [out key entry] (assoc out key (walk entry apply-fn (conj path key))))
                           (array-map)
                           val)

                :else val)]
     (apply-fn next path))))

;; Deep structural equality: numbers by value, bools never numbers.
(defn deepequal [a b]
  (cond
    (or (boolean? a) (boolean? b)) (and (boolean? a) (boolean? b) (= a b))
    ;; NaN equals NaN: deepequal is structural, not IEEE (as canonical).
    ;; NaN-ness is tested AFTER numeric coercion, the way numstr does it below:
    ;; isnum accepts every number? type, so a `double?` guard would miss
    ;; Float/NaN - which isnum accepts and == still reports unequal.
    (or (isnum a) (isnum b))
    (and (isnum a) (isnum b)
         (or (== a b)
             (and (Double/isNaN (double a))
                  (Double/isNaN (double b)))))
    (or (isabsent a) (isabsent b)) (and (isabsent a) (isabsent b))
    (or (nil? a) (nil? b)) (and (nil? a) (nil? b))

    (or (islist a) (islist b))
    (and (islist a) (islist b) (= (count a) (count b))
         (every? true? (map deepequal a b)))

    (or (ismap a) (ismap b))
    (and (ismap a) (ismap b) (= (count a) (count b))
         (every? (fn [[key entry]] (and (contains? b key) (deepequal entry (get b key)))) a))

    :else (= a b)))

;; The fewest digits that read back as the double. The doubles below a power
;; of two lie closer than those above it, so the text one step the other way
;; may read back where the nearest does not.
(defn- shortest ^BigDecimal [^double mag]
  (let [exact (BigDecimal. mag)]
    (loop [places 1]
      (let [near (.round exact (MathContext. (int places) RoundingMode/HALF_EVEN))
            other (if (neg? (.compareTo near exact))
                    (.add near (.ulp near))
                    (.subtract near (.ulp near)))]
        (cond
          (or (== mag (.doubleValue near)) (<= 17 places)) near
          (== mag (.doubleValue other)) other
          :else (recur (inc places)))))))

;; Lay a number out as JavaScript's String(val) does. Double/toString has a
;; layout of its own, and writes the smallest double as 4.9E-324.
(defn- jsnum [^double val]
  (let [near (.stripTrailingZeros (shortest (Math/abs val)))
        digits (str (.unscaledValue near))
        size (count digits)
        point (- size (.scale near))
        sign (if (neg? val) "-" "")]
    (cond
      (<= size point 21)
      (str sign digits (string/join (repeat (- point size) "0")))

      (< 0 point 22)
      (str sign (subs digits 0 point) "." (subs digits point))

      (< -6 point 1)
      (str sign "0." (string/join (repeat (- point) "0")) digits)

      :else
      (str sign (subs digits 0 1) (if (< 1 size) (str "." (subs digits 1)) "")
           (if (< point 1) "e-" "e+") (Math/abs (long (dec point)))))))

;; Render a number the same way in every port: 5.0 prints as 5.
(defn numstr [val]
  (let [asdouble (double val)]
    (cond
      (or (Double/isNaN asdouble) (Double/isInfinite asdouble)) "null"
      (and (== asdouble (Math/rint asdouble)) (< (Math/abs asdouble) 9007199254740992.0))
      (str (long asdouble))
      :else (jsnum asdouble))))

;; Render a string as a JSON string literal.
(defn quote-str [^String val]
  (let [out (StringBuilder. "\"")]
    (doseq [ch val]
      (cond
        (= \" ch) (.append out "\\\"")
        (= \\ ch) (.append out "\\\\")
        (= \newline ch) (.append out "\\n")
        (= \return ch) (.append out "\\r")
        (= \tab ch) (.append out "\\t")
        (< (int ch) 0x20) (.append out (format "\\u%04x" (int ch)))
        :else (.append out ch)))
    (.toString (.append out "\""))))

;; Compact JSON text with map keys sorted, identical in every port.
(defn jsonstr [val]
  (cond
    (isabsent val) "undefined"
    (nil? val) "null"
    (boolean? val) (if val "true" "false")
    (string? val) (quote-str val)
    (isnum val) (numstr val)
    (islist val) (str "[" (string/join "," (map jsonstr val)) "]")
    (ismap val) (str "{"
                     (string/join "," (map (fn [key] (str (quote-str (str key)) ":"
                                                          (jsonstr (get val key))))
                                           (sort (map str (keys val)))))
                     "}")
    :else (quote-str (str val))))

;; Strings verbatim, everything else as compact JSON.
(defn stringify [val]
  (if (string? val) val (jsonstr val)))

;; Render a path as a dotted string.
(defn pathify [path]
  (string/join "." (map str path)))
