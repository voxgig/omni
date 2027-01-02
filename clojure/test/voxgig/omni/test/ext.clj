;; RUN: clojure -M:test -m voxgig.omni.test.main
;;
;; The capability suite: spec/ext.json requires ctxargs, fn and wait, and
;; runs here beside the runner flag `all`. voxgig.omni.test.main runs these
;; cases after the Fibonacci suite.

(ns voxgig.omni.test.ext
  (:require [clojure.string :as string]
            [voxgig.omni.runner :as runner]
            [voxgig.omni.test.fib :as fib]
            [voxgig.omni.util :as u])
  (:import [java.util Locale]))

(defn- FIB [args] (fib/fib (first args)))
(defn- FIBSEQ [args] (fib/fibseq (first args)))
(defn- FIBRANGE [args] (fib/fibrange (first args) (second args)))
(defn- FIBINFO [args] (fib/fibinfo (first args)))

;; The pattern pins reach matchval and checkpattern through these subjects,
;; which count their calls so that the suite can tell a skipped entry.
(def ^:private PATTERNCALLS (atom 0))

(defn- MATCHVAL [[check base]]
  (swap! PATTERNCALLS inc)
  (runner/matchval check base))

(defn- CHECKPATTERN [[source]]
  (swap! PATTERNCALLS inc)
  (when-not (string? source)
    (throw (IllegalArgumentException. "checkpattern: the source is no text")))
  (or (runner/checkpattern source) ""))

(defn- fibprovider []
  (let [subjects {"fib" FIB "fibseq" FIBSEQ "fibrange" FIBRANGE "fibinfo" FIBINFO
                  "matchval" MATCHVAL "checkpattern" CHECKPATTERN}]
    {:subject (fn [name] (get subjects name))
     :contextify (fn [val] (assoc val "mark" "CTX"))}))

;; The ctxargs subject: the context comes first, and must arrive
;; contextified with its client attached.
(defn- FIBSHIFTED [[ctx start end]]
  (when-not (and (= "CTX" (get ctx "mark")) (some? (get ctx "client")))
    (throw (RuntimeException. "fib: context not delivered")))
  (let [shift (get ctx "shift")]
    (fib/fibrange (+ start shift) (+ end shift))))

(defn- extrunner [spec]
  ((runner/make-runner spec (fibprovider)) "fib"))

(defn- v1 [requires entries]
  {"OMNI" {"version" 1.0 "requires" requires} "fib" {"g" {"set" entries}}})

(defn- g [R] ((:set R) "g"))

(defn- refuses [run pattern]
  (let [err (try (run) nil (catch Throwable err err))]
    (when-not (and (some? err) (runner/omni-error? err) (re-find pattern (ex-message err)))
      (throw (IllegalStateException.
              (str "omni: expected a refusal matching " pattern ", got: "
                   (if (some? err) (ex-message err) "no error")))))))

(defn- capabilities []
  (doseq [cap ["ctxargs" "fn" "wait"]]
    (when-not (some #{cap} runner/CAPABILITIES)
      (throw (IllegalStateException. (str "omni: missing capability: " cap))))))

(defn- extgroup [specfile group subject]
  (let [R (extrunner (specfile "ext.json"))]
    ((:runset R) ((:set R) group) subject)))

(defn- patternentries [value]
  (let [own (if (and (map? value) (contains? #{"matchval" "checkpattern"} (get value "fn"))) 1 0)
        kids (cond
               (map? value) (vals value)
               (vector? value) value
               :else [])]
    (reduce + own (map patternentries kids))))

;; Every group of the section, as the spec that was loaded names them.
(defn- patterngroups [specfile]
  (let [P ((runner/make-runner (specfile "ext.json") (fibprovider)) "pattern")]
    (doseq [group (keys (:spec P))]
      ((:runset P) ((:set P) group) nil))))

(defn- pattern [specfile]
  (reset! PATTERNCALLS 0)
  (patterngroups specfile)
  (let [entries (patternentries (runner/loadspec (specfile "ext.json")))
        calls @PATTERNCALLS]
    (when (or (zero? entries) (not= entries calls))
      (throw (IllegalStateException.
              (str "omni: pattern: ran " calls " of " entries " entries"))))))

(defn- patternlocale [specfile]
  (let [before (Locale/getDefault)]
    (Locale/setDefault (Locale/forLanguageTag "tr-TR"))
    (try
      (patterngroups specfile)
      (finally (Locale/setDefault before)))))

(def ^:private OUTSIDE "pattern outside the subset: ")
(def ^:private LAZY "a lazy quantifier (the greedy one matches the same texts)")
(def ^:private HALF "half of a character past the BMP")
(def ^:private HIGH "\ud83d")
(def ^:private LOW "\ude00")

(defn- raises [message run]
  (let [err (try (run) nil (catch Throwable err err))]
    (when-not (and (some? err) (runner/omni-error? err) (= message (ex-message err)))
      (throw (IllegalStateException.
              (str "omni: expected [" message "], got ["
                   (if (some? err) (ex-message err) "no error") "]"))))))

(defn- found [want value expected]
  (let [got (runner/matchval want value)]
    (when (not= expected got)
      (throw (IllegalStateException.
              (str "omni: matchval " (u/jsonstr [want value]) " gave " got))))))

;; No sentence stands for a source inside the subset.
(defn- checked [source what]
  (let [want (when (some? what) (str OUTSIDE what ": /" source "/"))
        got (runner/checkpattern source)]
    (when (not= want got)
      (throw (IllegalStateException.
              (str "omni: checkpattern " (u/jsonstr source) " gave [" got "], not [" want "]"))))))

(defn- nest [open depth]
  (str (string/join (repeat depth open)) "a" (string/join (repeat depth ")"))))

(defn- outsideentry []
  (let [R (extrunner (v1 [] [{"in" -3.0 "err" "/index+?/"}
                             {"in" 5.0 "out" 5.0 "match" {"out" "/5{,2}/"}}
                             {"in" 6.0 "out" 8.0}]))
        lazyline (str "fib[0]: " OUTSIDE LAZY " at 6: /index+?/\n")
        countline (str "fib[1]: " OUTSIDE "a { that opens no count (write \\{) at 1: /5{,2}/\n")
        message (fn [run]
                  (try
                    (run)
                    ""
                    (catch clojure.lang.ExceptionInfo err
                      (if (runner/omni-error? err) (ex-message err) (throw err)))))
        all (message #((:runsetflags R) (g R) {:all true} FIB))
        alone (message #((:runset R) (g R) FIB))]
    (when-not (and (string/starts-with? all "omni: fib: 2 of 3 entries failed\n")
                   (string/includes? all lazyline)
                   (string/includes? all countline))
      (throw (IllegalStateException. (str "omni: with all, got [" all "]"))))
    (when-not (string/starts-with? alone (str "omni: " lazyline))
      (throw (IllegalStateException. (str "omni: without all, got [" alone "]"))))))

(defn- enginelimits []
  (let [text (str "a" (string/join (repeat 1000000 "x")) "b")
        subject (fn [[n]]
                  (cond
                    (neg? n) (throw (IllegalArgumentException. ^String text))
                    (zero? n) text
                    :else n))
        message (fn [run]
                  (try
                    (run)
                    ""
                    (catch clojure.lang.ExceptionInfo err
                      (if (runner/omni-error? err) (ex-message err) (throw err)))))]
    (doseq [source [(string/join (repeat 100000 "a?")) "(a|x)*b"]]
      (let [want (str "/" source "/")
            refused (str "pattern the engine refuses: " want)
            R (extrunner (v1 ["wait"] [{"in" -1.0 "err" want}
                                       {"in" -1.0 "err" true "match" {"err" {"message" want}}}
                                       {"in" 0.0 "match" {"out" want}}
                                       {"in" -1.0 "err" want "wait" {"cause" "engine#1"}}
                                       {"in" 1.0 "out" 1.0}]))
            _ (checked source nil)
            _ (raises (str "omni: " refused) #(runner/matchval want text))
            all (message #((:runsetflags R) (g R) {:all true} subject))
            alone (message #((:runset R) (g R) subject))]
        (when-not (and (string/starts-with? all "omni: fib: 3 of 5 entries failed\n")
                       (every? #(string/includes? all (str "fib[" % "]: " refused "\n")) [0 1 2]))
          (throw (IllegalStateException. (str "omni: with all, got " (count all) " characters"))))
        (when-not (string/starts-with? alone (str "omni: fib[0]: " refused "\n"))
          (throw (IllegalStateException.
                  (str "omni: without all, got " (count alone) " characters"))))))))

(defn- matchvalraises []
  (raises (str "omni: " OUTSIDE LAZY " at 2: /a+?/")
          #(runner/matchval "/a+?/" "aa"))
  (raises (str "omni: " OUTSIDE "a { that opens no count (write \\{) at 1: /a{,3}/")
          #(runner/matchval "/a{,3}/" "a{,3}")))

(defn- formbeforegate []
  (found "/a+?/" "/a+?/" true)
  (found "a+?" "xA+?x" true)
  (found "/a\n+?/" "x/A\n+?/x" true)
  (found "/a\r+?/" "x/A\r+?/x" true)
  (found "/a\u2028+?/" "x/A\u2028+?/x" true)
  (found "/a\u2029+?/" "x/A\u2029+?/x" true)
  (found "//" "a//b" true))

(defn- checkpatternanswers []
  (checked "a+" nil)
  (checked "a+?" (str LAZY " at 2"))
  (checked "" "an empty pattern at 0"))

(defn- halfoutside []
  (checked HIGH (str HALF " at 0"))
  (checked LOW (str HALF " at 0"))
  (checked (str "a" LOW) (str HALF " at 1"))
  (checked (str LOW HIGH) (str HALF " at 0"))
  (checked (str "\\" HIGH) (str HALF " at 1"))
  (checked (str "[" HIGH "]") (str HALF " at 1"))
  (checked (str "a" HIGH "+") (str HALF " at 1"))
  (checked (str "(?:" HIGH LOW ")+") nil)
  (checked (str HIGH LOW "+") "a quantifier on a character past the BMP (group it) at 2")
  (checked (str "[" HIGH LOW "]") "a character past the BMP in a class at 1")
  (checked "\\ud83d" (str HALF " at 0"))
  (checked "\\ud83d\\ude00" (str HALF " at 0")))

(defn- halfintext []
  (found "/^.$/" HIGH true)
  (found "/^.$/" LOW true)
  (found "/^..$/" (str HIGH LOW) true)
  (found "/^.$/" (str HIGH LOW) false)
  (found "/^..$/" (str LOW HIGH) true)
  (found "/^[^a]$/" HIGH true)
  (found "/^\\W$/" LOW true)
  (found "/^\\w$/" LOW false)
  (found "/^\\S$/" HIGH true)
  (found "/a.b/" (str "a" HIGH "b") true)
  (found "/^a.b$/" (str "a" HIGH LOW "b") false)
  (found "/\\bx/" (str HIGH "x") true)
  (found "/^\\D\\D$/" (str LOW LOW) true)
  (found "x" (str HIGH "X" LOW) true)
  (found HIGH HIGH true)
  (found HIGH (str "a" HIGH "b") true)
  (raises (str "omni: " OUTSIDE HALF " at 0: /" HIGH "/")
          #(runner/matchval (str "/" HIGH "/") (str "a" HIGH))))

(defn- bounds []
  (doseq [source ["a{0999}" "a{1000}" "a{0,1000}" "a{1000,}" "((a{10}){10}){10}"
                  "(a{0}){1000}" "(a{1000}){0}" "(a?){1000}" "(a{1000})*" "\\xff" "\\uffff"
                  "\\u0000" "[\\x00-\\uffff]" "\\ud7ff\\ue000"]]
    (checked source nil))
  (doseq [source ["a{1001}" "a{01000}" "a{1000,1001}" "a{4294967297}"
                  "a{18446744073709551617}" "a{99999999999999999999}"]]
    (checked source "a count past 1000 at 1"))
  (checked "a{2,1}" "a count out of order at 1")
  (checked "((a{10}){10}){11}" "counts that multiply past 1000 at 0")
  (checked "(a{2}){501}" "counts that multiply past 1000 at 0")

  (checked (nest "(" 50) nil)
  (checked (nest "(?:" 50) nil)
  (checked (nest "(" 51) "groups nested past 50 at 50")

  (let [many (string/join (repeat 70000 "a"))]
    (checked (str many "b") nil)
    (checked (str many "+?") (str LAZY " at 70001")))

  (let [text (str "a" (string/join (repeat 1000 "x")) "b")]
    (found "/^a[^b]{1000}b$/" text true)
    (found "/^a[^b]{999}b$/" text false)
    (found "/^(?:ax*)+b$/" text true)))

(defn- keyorder []
  (let [names ["b" "a" "\uffee" (str HIGH LOW) "10" "9" "\u00e9" "e\u0301" "Z"]
        built (reduce (fn [out name] (assoc out name 1.0)) (array-map) names)
        want (str "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\""
                  HIGH LOW "\":1,\"\uffee\":1}")
        got (u/jsonstr built)]
    (when (not= want got)
      (throw (IllegalStateException. (str "omni: jsonstr gave " got))))))

(defn- stalewait []
  (let [R (extrunner (v1 ["wait"] [{"in" 5.0 "out" 5.0 "wait" {"cause" "gone#1"}}]))]
    (refuses #((:runset R) (g R) FIB) #"\[0\]: stale wait: gone#1")))

(defn- waitflagholds []
  (let [R (extrunner (v1 [] [{"id" "a" "in" 6.0 "out" 9.0} {"in" 7.0 "out" 13.0}]))]
    ((:runsetflags R) (g R) {:wait {"a" {"cause" "flag#1"}}} FIB)))

(defn- waitflagstale []
  (let [R (extrunner (v1 [] [{"id" "a" "in" 6.0 "out" 8.0}]))]
    (refuses #((:runsetflags R) (g R) {:wait {"a" {"cause" "flag#1"}}} FIB)
             #"stale wait: flag#1")))

(defn- waitflagnoentry []
  (let [R (extrunner (v1 [] [{"id" "a" "in" 6.0 "out" 8.0}]))]
    (refuses #((:runsetflags R) (g R) {:wait {"zz" {"cause" "c"}}} FIB)
             #"wait names no entry: zz")))

(defn- waitnocause []
  (let [R (extrunner (v1 ["wait"] [{"in" 6.0 "out" 9.0 "wait" {}}]))]
    (refuses #((:runset R) (g R) FIB) #"entry wait has no cause")))

(defn- unknownunlessrequired []
  (let [W (extrunner (v1 [] [{"in" 6.0 "out" 9.0 "wait" {"cause" "c"}}]))
        F (extrunner (v1 [] [{"fn" "fib" "in" 6.0 "out" 8.0}]))]
    (refuses #((:runset W) (g W) FIB) #"unknown entry field: wait")
    (refuses #((:runset F) (g F) FIB) #"unknown entry field: fn")))

(defn- unknownfn []
  (let [R (extrunner (v1 ["fn"] [{"fn" "nope" "in" 6.0 "out" 8.0}]))]
    (refuses #((:runset R) (g R) FIB) #"unknown fn: nope")))

(defn- ctxwithargs []
  (let [N (extrunner (v1 [] [{"ctx" {"shift" 0.0} "args" [0.0 1.0] "out" [0.0 1.0]}]))
        I (extrunner (v1 ["ctxargs"] [{"in" 1.0 "ctx" {"shift" 0.0} "out" [0.0]}]))]
    (refuses #((:runset N) (g N) FIBSHIFTED) #"more than one of in, args, ctx")
    (refuses #((:runset I) (g I) FIBSHIFTED) #"entry has in beside args or ctx")))

(defn- legacyignores []
  (let [R (extrunner {"fib" {"g" {"set" [{"in" 6.0 "out" 8.0 "fn" "nope" "wait" {"cause" "c"}}]}}})]
    ((:runset R) (g R) FIB)))

(defn- allfailures []
  (let [R (extrunner (v1 [] [{"in" 5.0 "out" 6.0} {"in" 6.0 "out" 8.0} {"in" 7.0 "out" 14.0}]))]
    (refuses #((:runsetflags R) (g R) {:all true} FIB)
             #"(?s)^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch")
    (refuses #((:runset R) (g R) FIB) #"^omni: fib\[0\]: result mismatch")))

(defn- raisinghook []
  (let [boom (fn [_] (throw (RuntimeException. "contextify boom")))
        provider {:subject (fn [_] FIB) :contextify boom}
        run (fn [spec] ((runner/make-runner spec provider) "fib"))
        E (run (v1 [] [{"ctx" {"n" 6.0} "err" "contextify boom"}]))
        U (run (v1 [] [{"ctx" {"n" 6.0} "out" 8.0}]))
        W (run (v1 ["wait"] [{"ctx" {"n" 6.0} "out" 8.0 "wait" {"cause" "hook#1"}}]))
        F ((runner/make-runner
            (v1 ["fn"] [{"fn" "boom" "in" 6.0 "err" "subject boom"}])
            {:subject (fn [name]
                        (when (= "boom" name)
                          (throw (RuntimeException. "subject boom")))
                        FIB)})
           "fib")]
    ((:runset E) (g E) FIB)
    (refuses #((:runset U) (g U) FIB) #"\[0\]: unexpected error\n\s+actual:\s+contextify boom")
    ((:runset W) (g W) FIB)
    ((:runset F) (g F) FIB)))

(defn- prestartheld []
  (let [provider {:subject (fn [name]
                             (cond
                               (= "boom" name) (throw (RuntimeException. "subject boom"))
                               (= "fib" name) FIB
                               :else nil))}
        run (fn [spec] ((runner/make-runner spec provider) "fib"))
        H (run (v1 ["fn" "wait"] [{"fn" "boom" "in" 6.0 "out" 8.0 "wait" {"cause" "hook#2"}}]))
        S (run (v1 ["fn" "wait"] [{"fn" "boom" "in" 6.0 "err" "subject boom"
                                   "wait" {"cause" "hook#3"}}]))]
    ((:runset H) (g H) FIB)
    (refuses #((:runset S) (g S) FIB) #"\[0\]: stale wait: hook#3")))

;; A nil subject is how runset is given none.
(defn- fnnodefault []
  (let [provider {:subject (fn [name] (when (= "fibx" name) FIB))}
        run (fn [spec] ((runner/make-runner spec provider) "fib"))
        R (run (v1 ["fn"] [{"fn" "fibx" "in" 6.0 "out" 8.0}]))
        N (run (v1 ["fn"] [{"fn" "fibx" "in" 6.0 "out" 8.0} {"in" 6.0 "out" 8.0}]))
        L (run (v1 [] [{"in" 6.0 "out" 8.0}]))]
    ((:runset R) (g R) nil)
    (refuses #((:runset N) (g N) nil) #"^omni: no test subject for: fib$")
    (refuses #((:runset L) (g L) nil) #"^omni: no test subject for: fib$")))

(defn- ownwaitid []
  (let [R (extrunner (v1 [] [{"id" "constructor" "in" 6.0 "out" 8.0}
                             {"id" "toString" "in" 7.0 "out" 13.0}]))]
    ((:runset R) (g R) FIB)
    ((:runsetflags R) (g R) {:wait {}} FIB)))

;; Each case as [name body], for the main harness to run and count.
(defn cases [specfile]
  [["ext: capabilities" capabilities]
   ["ext: ctxargs" #(extgroup specfile "ctxargs" FIBSHIFTED)]
   ["ext: fn" #(extgroup specfile "fn" FIB)]
   ["ext: wait" #(extgroup specfile "wait" FIB)]
   ["ext: pattern" #(pattern specfile)]
   ["ext: pattern: every answer is the same in every locale" #(patternlocale specfile)]
   ["ext: a waiting entry that passes fails the set" stalewait]
   ["ext: the wait flag holds an entry by id" waitflagholds]
   ["ext: the wait flag fails when its entry passes" waitflagstale]
   ["ext: the wait flag must name an entry" waitflagnoentry]
   ["ext: a wait needs a cause" waitnocause]
   ["ext: wait and fn are unknown fields unless required" unknownunlessrequired]
   ["ext: an unknown fn is a spec error" unknownfn]
   ["ext: ctx with args needs ctxargs, and never takes in" ctxwithargs]
   ["ext: a legacy spec ignores fn and wait" legacyignores]
   ["ext: a raising hook is the entry's error, not the set's" raisinghook]
   ["ext: a waiting entry holds a hook's error raised before the subject starts" prestartheld]
   ["ext: fn needs no default subject, but an entry without fn does" fnnodefault]
   ["ext: a wait is found by an id the entry owns, never an inherited one" ownwaitid]
   ["ext: all reports every failure at once" allfailures]
   ["ext: an entry whose want is a pattern outside the subset fails, with the gate's sentence"
    outsideentry]
   ["ext: a pattern, or a text, that the engine gives up on fails its entry, and the run goes on"
    enginelimits]
   ["ext: matchval raises on a pattern outside the subset" matchvalraises]
   ["ext: equality and the form of a want come before the gate" formbeforegate]
   ["ext: checkpattern answers with nothing or one sentence" checkpatternanswers]
   ["ext: half of a character past the BMP is outside, wherever it stands" halfoutside]
   ["ext: half of a character past the BMP in a text is a unit like any other" halfintext]
   ["ext: a count and a nesting are held at their bounds, whatever the digits" bounds]
   ["ext: jsonstr writes the keys of a map in the order of their code units" keyorder]])
