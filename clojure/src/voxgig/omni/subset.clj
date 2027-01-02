;; The pattern subset: the gate that says which sources a /pattern/ want may
;; hold, and the translator that writes one for java.util.regex. The gate is
;; that of the canonical (typescript/src/Pattern.ts), sentence for sentence.
;; A source and a text are read by UTF-16 unit, as a RegExp with no flag does.

(ns voxgig.omni.subset
  (:refer-clojure :exclude [complement find])
  (:import [java.util Locale]
           [java.util.regex Pattern PatternSyntaxException]))

(def ^:private MAXCOUNT 1000)
(def ^:private MAXDEPTH 50)

(def ^:private DIGIT [[0x30 0x39]])
(def ^:private WORD [[0x30 0x39] [0x41 0x5a] [0x5f 0x5f] [0x61 0x7a]])
(def ^:private SPACE [[0x09 0x0d] [0x20 0x20] [0xa0 0xa0] [0x1680 0x1680] [0x2000 0x200a]
                      [0x2028 0x2029] [0x202f 0x202f] [0x205f 0x205f] [0x3000 0x3000]
                      [0xfeff 0xfeff]])
(def ^:private LINEEND [[0x0a 0x0a] [0x0d 0x0d] [0x2028 0x2029]])

;; The letter after a backslash, and the unit the two stand for.
(def ^:private CONTROL {\t 0x09 \n 0x0a \v 0x0b \f 0x0c \r 0x0d})
(def ^:private SETS #{\d \D \w \W \s \S})
(def ^:private SYNTAX (set "^$\\.*+?()[]{}|/"))

(def ^:private NOCOUNT "a { that opens no count (write \\{)")

;; A half is handed to the host as one character of plane 15, this far up.
(def ^:private HALF (- 0xf0000 0xd800))

(def ^:private WORDSET "[0-9A-Za-z_]")
(def ^:private BOUNDARY
  (str "(?:(?<=" WORDSET ")(?!" WORDSET ")|(?<!" WORDSET ")(?=" WORDSET "))"))
(def ^:private NOBOUNDARY
  (str "(?:(?<=" WORDSET ")(?=" WORDSET ")|(?<!" WORDSET ")(?!" WORDSET "))"))

;; Why a source is outside the subset, and at which unit.
(defn- refuse [what at]
  (throw (ex-info what {::what what ::at at})))

(defn- sentence [err source]
  (let [{::keys [what at]} (ex-data err)]
    (str "pattern outside the subset: " what " at " at ": /" source "/")))

(defn- ishigh [unit] (<= 0xd800 unit 0xdbff))

(defn- islow [unit] (<= 0xdc00 unit 0xdfff))

(defn- ishalf [unit] (<= 0xd800 unit 0xdfff))

(defn- unitat ^long [^String src ^long index] (long (int (.charAt src index))))

(defn- at?
  ([src pos ch] (at? src pos ch 0))
  ([^String src pos ch offset]
   (let [index (+ pos offset)]
     (and (< index (.length src)) (= (long ch) (unitat src index))))))

;; The character at `index` as a sentence names it: both halves of one past the BMP.
(defn- named [src index]
  (subs src index (if (ishigh (unitat src index)) (+ index 2) (inc index))))

(defn- complement [ranges]
  (let [[out from] (reduce (fn [[out from] [lo hi]]
                             [(if (< from lo) (conj out [from (dec lo)]) out) (inc hi)])
                           [[] 0]
                           ranges)]
    (if (<= from 0xffff) (conj out [from 0xffff]) out)))

;; The value of `size` hex digits at `start`, or nil.
(defn- hexval [^String src start size]
  (when (<= (+ start size) (.length src))
    (loop [step 0
           value 0]
      (if (= step size)
        value
        (let [unit (unitat src (+ start step))
              digit (long (cond
                            (<= 0x30 unit 0x39) (- unit 0x30)
                            (<= 0x41 unit 0x46) (- unit 0x37)
                            (<= 0x61 unit 0x66) (- unit 0x57)
                            :else -1))]
          (when-not (neg? digit)
            (recur (inc step) (+ (* value 16) digit))))))))

;; The unit an escape stands for and where the source goes on. A set or a
;; boundary has no unit, and is left unread. `pos` is past the backslash.
(defn- escaped [^String src pos inclass]
  (let [start (dec pos)]
    (when (<= (.length src) pos)
      (refuse "a backslash at the end" start))

    (let [ch (.charAt src pos)]
      (cond
        (contains? CONTROL ch) [(get CONTROL ch) (inc pos)]

        (= \x ch)
        (let [value (hexval src (inc pos) 2)]
          (when (nil? value)
            (refuse "\\x without two hex digits" start))
          [value (+ pos 3)])

        (= \u ch)
        (let [value (hexval src (inc pos) 4)]
          (when (nil? value)
            (refuse "\\u without four hex digits" start))
          (when (ishalf value)
            (refuse "half of a character past the BMP" start))
          [value (+ pos 5)])

        (or (contains? SYNTAX ch) (and inclass (= \- ch))) [(int ch) (inc pos)]

        (or (contains? SETS ch) (and (not inclass) (or (= \b ch) (= \B ch)))) [nil pos]

        (and inclass (= \b ch)) [0x08 (inc pos)]

        :else (refuse (str "the escape \\" (named src pos)) start)))))

(defn- negated? [name] (or (= \D name) (= \W name) (= \S name)))

;; The ranges of the set an escape names.
(defn- setranges [name]
  (case name
    (\d \D) DIGIT
    (\w \W) WORD
    SPACE))

;; One member of a class and where the source goes on: its unit, or the
;; ranges of the set it names.
(defn- member [^String src pos open]
  (when (<= (.length src) pos)
    (refuse "a class that does not end" open))

  (let [ch (.charAt src pos)]
    (when (= \[ ch)
      (refuse "a [ in a class (write \\[)" pos))
    (when (ishigh (int ch))
      (refuse "a character past the BMP in a class" pos))

    (if (not= \\ ch)
      [(int ch) nil (inc pos)]
      (let [[unit after] (escaped src (inc pos) true)]
        (if (some? unit)
          [unit nil after]
          (let [name (.charAt src after)
                ranges (setranges name)]
            [nil (if (negated? name) (complement ranges) ranges) (inc after)]))))))

(defn- readclass [^String src open]
  (let [negated (at? src (inc open) \^)
        start (if negated (+ open 2) (inc open))]
    (when (at? src start \])
      (refuse "a class with no member, or with ] as its first" open))

    (loop [pos start
           ranges []
           leading true]
      (cond
        (at? src pos \]) [{:kind :class :ranges ranges :negated negated} (inc pos)]

        (<= (.length src) pos) (refuse "a class that does not end" open)

        (at? src pos \-)
        (do
          (when (and (not leading) (not (at? src pos \] 1)))
            (refuse "a hyphen in a class that is neither first, last nor between two characters"
                    pos))
          (recur (inc pos) (conj ranges [0x2d 0x2d]) false))

        :else
        (let [[from fromset after] (member src pos open)]
          (if (or (not (at? src after \-)) (at? src after \] 1))
            (recur after (if (some? fromset) (into ranges fromset) (conj ranges [from from])) false)
            (let [tostart (inc after)]
              (when (some? fromset)
                (refuse "a range from a class escape" pos))
              (when (<= (.length src) tostart)
                (refuse "a class that does not end" open))
              (when (at? src tostart \-)
                (refuse "a range to an unescaped hyphen" tostart))

              (let [[to toset end] (member src tostart open)]
                (when (some? toset)
                  (refuse "a range to a class escape" tostart))
                (when (< to from)
                  (refuse "a range out of order" pos))
                ;; What follows a range starts a new member: a hyphen there
                ;; would be a third end.
                (when (and (at? src end \-) (not (at? src end \] 1)))
                  (refuse "a hyphen after a range" end))
                (recur end (conj ranges [from to]) false)))))))))

;; The digits at `scan` as a number, or nil when there is none, and where
;; they end. `start` is where the count opens.
(defn- number [^String src scan start]
  (loop [at scan
         value 0]
    (if (and (< at (.length src)) (<= 0x30 (unitat src at) 0x39))
      (do
        (when (<= 4 (- at scan))
          (refuse (str "a count past " MAXCOUNT) start))
        (recur (inc at) (+ (* value 10) (- (unitat src at) 0x30))))
      [(when (< scan at) value) at])))

;; A count is {m}, {m,} or {m,n}, digits only: its least, its most, which is
;; nil when there is none, and where the source goes on.
(defn- readcount [src start]
  (let [[least scan] (number src (inc start) start)]
    (when (nil? least)
      (refuse NOCOUNT start))

    (let [[most scan] (cond
                        (not (at? src scan \,)) [least scan]
                        (at? src scan \} 1) [nil (inc scan)]
                        :else (let [[most after] (number src (inc scan) start)]
                                (when (nil? most)
                                  (refuse NOCOUNT start))
                                [most after]))]
      (when-not (at? src scan \})
        (refuse NOCOUNT start))
      (when (and (some? most) (< most least))
        (refuse "a count out of order" start))
      (when (or (< MAXCOUNT least) (and (some? most) (< MAXCOUNT most)))
        (refuse (str "a count past " MAXCOUNT) start))
      [least most (inc scan)])))

(declare readalt)

;; `depth` is the number of groups the atom stands in.
(defn- readatom [^String src start depth]
  (let [ch (.charAt src start)]
    (cond
      (= \( ch)
      (let [inside (cond
                     (not (at? src start \? 1)) (inc start)
                     (at? src start \: 2) (+ start 3)
                     :else (refuse "a group that opens with (? and is not (?:" start))]
        (when (<= MAXDEPTH depth)
          (refuse (str "groups nested past " MAXDEPTH) start))

        (let [[inner after] (readalt src inside (inc depth))]
          (when-not (at? src after \))
            (refuse "a group that does not close" start))
          [{:kind :group :inner inner} (inc after)]))

      (= \[ ch) (readclass src start)
      (= \. ch) [{:kind :class :ranges LINEEND :negated true} (inc start)]
      (= \^ ch) [{:kind :start} (inc start)]
      (= \$ ch) [{:kind :end} (inc start)]

      (= \\ ch)
      (let [[unit after] (escaped src (inc start) false)]
        (if (some? unit)
          [{:kind :char :unit unit} after]
          (let [name (.charAt src after)]
            (if (or (= \b name) (= \B name))
              [{:kind :boundary :negated (= \B name)} (inc after)]
              [{:kind :class :ranges (setranges name) :negated (negated? name)} (inc after)]))))

      (or (= \* ch) (= \+ ch) (= \? ch)) (refuse "a quantifier with nothing to repeat" start)

      (= \{ ch) (refuse "a { with nothing to repeat (write \\{)" start)

      (or (= \} ch) (= \] ch))
      (refuse (str "a " ch " that closes nothing (write it with a backslash)") start)

      ;; Both of its units, in order. A quantifier here would repeat the second alone.
      (ishigh (int ch))
      (let [after (+ start 2)]
        (when (or (at? src after \*) (at? src after \+) (at? src after \?) (at? src after \{))
          (refuse "a quantifier on a character past the BMP (group it)" after))
        [{:kind :seq :nodes [{:kind :char :unit (int ch)}
                             {:kind :char :unit (unitat src (inc start))}]}
         after])

      :else [{:kind :char :unit (int ch)} (inc start)])))

(defn- readterm [src start depth]
  (let [[inner pos] (readatom src start depth)
        [least most after] (cond
                             (at? src pos \*) [0 nil (inc pos)]
                             (at? src pos \+) [1 nil (inc pos)]
                             (at? src pos \?) [0 1 (inc pos)]
                             (at? src pos \{) (readcount src pos)
                             :else nil)]
    (if (nil? after)
      [inner pos]
      (do
        (when (contains? #{:start :end :boundary} (:kind inner))
          (refuse "a quantifier on an assertion" pos))
        (when (at? src after \?)
          (refuse "a lazy quantifier (the greedy one matches the same texts)" after))
        (when (or (at? src after \*) (at? src after \+) (at? src after \{))
          (refuse "a quantifier on a quantifier" after))
        [{:kind :repeat :inner inner :min least :max most} after]))))

(defn- readseq [^String src start depth]
  (loop [pos start
         nodes []]
    (if (and (< pos (.length src)) (not (at? src pos \|)) (not (at? src pos \))))
      (let [[node after] (readterm src pos depth)]
        (recur after (conj nodes node)))
      [{:kind :seq :nodes nodes} pos])))

(defn- readalt [src start depth]
  (let [[head pos] (readseq src start depth)]
    (if-not (at? src pos \|)
      [head pos]
      (loop [pos pos
             branches [head]]
        (if (at? src pos \|)
          (let [[branch after] (readseq src (inc pos) depth)]
            (recur after (conj branches branch)))
          [{:kind :alt :nodes branches} pos])))))

;; Counts multiply through nesting, and the product has a ceiling of its own.
(defn- weigh [node room]
  (case (:kind node)
    :repeat (let [most (or (:max node) (:min node))]
              (when (< room most)
                (refuse (str "counts that multiply past " MAXCOUNT) 0))
              (weigh (:inner node) (if (pos? most) (quot room most) room)))
    :group (weigh (:inner node) room)
    (:seq :alt) (doseq [kid (:nodes node)]
                  (weigh kid room))
    nil))

;; The tree of a source in the subset.
(defn parse [^String source]
  (let [size (.length source)]
    (loop [at 0]
      (when (< at size)
        (let [unit (unitat source at)]
          (cond
            (and (ishigh unit) (< (inc at) size) (islow (unitat source (inc at)))) (recur (+ at 2))
            (ishalf unit) (refuse "half of a character past the BMP" at)
            :else (recur (inc at))))))

    (when (zero? size)
      (refuse "an empty pattern" 0))

    (let [[root pos] (readalt source 0 0)]
      (when (< pos size)
        (refuse "a ) that closes nothing" pos))
      ;; Reported last, so that any other refusal of the source comes first.
      (weigh root MAXCOUNT)
      root)))

(defn- one [^StringBuilder out value]
  (if (or (<= 0x30 value 0x39) (<= 0x41 value 0x5a) (<= 0x61 value 0x7a))
    (.append out (char value))
    (let [hex (.toUpperCase (Integer/toHexString value) Locale/ROOT)]
      (.. out (append "\\x{") (append hex) (append "}")))))

(defn- span [^StringBuilder out lo hi]
  (one out lo)
  (when (not= lo hi)
    (.append out \-)
    (one out hi)))

(defn- write [^StringBuilder out node]
  (case (:kind node)
    :char (let [unit (:unit node)]
            (one out (if (ishalf unit) (+ unit HALF) unit)))
    :class (do
             (.append out (if (:negated node) "[^" "["))
             ;; A range is cut at the halves, and its part among them moved
             ;; as the text's are.
             (doseq [[lo hi] (:ranges node)]
               (when (<= lo 0xd7ff)
                 (span out lo (min hi 0xd7ff)))
               (when (and (<= 0xd800 hi) (<= lo 0xdfff))
                 (span out (+ (max lo 0xd800) HALF) (+ (min hi 0xdfff) HALF)))
               (when (<= 0xe000 hi)
                 (span out (max lo 0xe000) hi)))
             (.append out \]))
    :start (.append out "\\A")
    :end (.append out "\\z")
    :boundary (.append out ^String (if (:negated node) NOBOUNDARY BOUNDARY))
    :group (do
             (.append out "(?:")
             (write out (:inner node))
             (.append out \)))
    :seq (doseq [kid (:nodes node)]
           (write out kid))
    :alt (doseq [[index branch] (map-indexed vector (:nodes node))]
           (when (pos? index)
             (.append out \|))
           (write out branch))
    :repeat (let [inner (:inner node)
                  least (:min node)
                  most (:max node)
                  whole (contains? #{:char :class :group} (:kind inner))]
              (when-not whole
                (.append out "(?:"))
              (write out inner)
              (when-not whole
                (.append out \)))
              (.append out ^String (cond
                                     (and (= 0 least) (nil? most)) "*"
                                     (and (= 1 least) (nil? most)) "+"
                                     (and (= 0 least) (= 1 most)) "?"
                                     (= least most) (str "{" least "}")
                                     (nil? most) (str "{" least ",}")
                                     :else (str "{" least "," most "}"))))))

;; The tree as a pattern for java.util.regex, which reads no escape the author wrote.
(defn emit [root]
  (let [out (StringBuilder. "(?:")]
    (write out root)
    (.toString (.append out \)))))

;; The text the host is handed: each half is one character, as the pattern names it.
(defn maptext [^String text]
  (let [out (StringBuilder. (.length text))]
    (dotimes [index (.length text)]
      (let [unit (.charAt text index)]
        (if (ishalf (int unit))
          (.appendCodePoint out (int (+ (int unit) HALF)))
          (.append out unit))))
    (.toString out)))

(defn- outside [err source]
  (if (contains? (ex-data err) ::at)
    (sentence err source)
    (throw err)))

;; Nil when the source is in the subset, otherwise one sentence that says why not.
(defn checkpattern [source]
  (try
    (parse source)
    nil
    (catch clojure.lang.ExceptionInfo err
      (outside err source))))

(defn- enginerefuses [source]
  (str "pattern the engine refuses: /" source "/"))

;; Whether the source's pattern is found anywhere in the text, or one sentence
;; where the gate or the engine refuses it.
(defn find [source text]
  (let [tree (try
               (parse source)
               (catch clojure.lang.ExceptionInfo err
                 (outside err source)))]
    (if (string? tree)
      tree
      (let [^String written (emit tree)
            ^String mapped (maptext text)]
        (try
          (.find (.matcher (Pattern/compile written) mapped))
          (catch PatternSyntaxException _ (enginerefuses source))
          (catch StackOverflowError _ (enginerefuses source)))))))
