// Randomized differential testing: after every update, the incremental closure
// must equal a from-scratch naive evaluation of the current EDB. The naive
// evaluator below deliberately shares no matching/join code with the engine.

priv struct Rng {
  mut state : UInt64
}

fn Rng::next(self : Rng) -> Int {
  // xorshift64*
  let mut x = self.state
  x = x ^ (x >> 12)
  x = x ^ (x << 25)
  x = x ^ (x >> 27)
  self.state = x
  ((x * 2685821657736338717UL) >> 33).to_int()
}

fn Rng::below(self : Rng, n : Int) -> Int {
  self.next() % n
}

let schema : ReadOnlyArray[(String, Int)] = [("e", 2), ("f", 2), ("p", 2), ("q", 1), ("s", 0), ("t", 1)]
let domain : ReadOnlyArray[String] = ["a", "b", "c", "d"]
let vars : ReadOnlyArray[String] = ["$x", "$y", "$z", "$w"]

fn random_atom(rng : Rng, var_bias : Int) -> Atom {
  let (name, arity) = schema[rng.below(schema.length())]
  let terms = ReadOnlyArray::makei(arity, _ => {
    if rng.below(10) < var_bias { vars[rng.below(vars.length())] } else { domain[rng.below(domain.length())] }
  })
  { predicate: name, terms }
}

fn random_rule(rng : Rng) -> Rule {
  let size = rng.below(4) // 0..3 body atoms
  let body = ReadOnlyArray::makei(size, _ => random_atom(rng, 8))
  let bound : Array[String] = []
  for a in body { for t in a.terms { if t.has_prefix("$") { bound.push(t) } } }
  let head0 = random_atom(rng, 7)
  // Make the head safe: unbound head variables become bound ones or constants.
  let terms = head0.terms.map(t => {
    if !t.has_prefix("$") || bound.contains(t) { t }
    else if bound.length() > 0 { bound[rng.below(bound.length())] }
    else { domain[rng.below(domain.length())] }
  })
  { head: { predicate: head0.predicate, terms }, body }
}

fn random_fact(rng : Rng) -> Fact {
  let (name, arity) = schema[rng.below(schema.length())]
  { predicate: name, values: ReadOnlyArray::makei(arity, _ => domain[rng.below(domain.length())]) }
}

fn ro(a : Array[Fact]) -> ReadOnlyArray[Fact] {
  ReadOnlyArray::makei(a.length(), i => a[i])
}

fn fact_key(f : Fact) -> String {
  f.predicate + "(" + f.values.iter().fold(init="", (acc, v) => acc + v + ",") + ")"
}

// Naive bottom-up evaluation with a plain substitution search.
fn naive_closure(rules : ReadOnlyArray[Rule], edb : Array[Fact]) -> Map[String, Array[Row]] {
  let known : Map[String, Unit] = Map([])
  let rel : Map[String, Array[Row]] = Map([])
  fn add(name : String, row : Row) -> Bool {
    let key = fact_key({ predicate: name, values: row })
    if known.contains(key) { return false }
    known[key] = ()
    rel.get_or_init(name, () => []).push(row)
    true
  }
  for f in edb { ignore(add(f.predicate, f.values)) }
  let mut changed = true
  while changed {
    changed = false
    for rule in rules {
      let found : Array[Row] = []
      fn search(i : Int, subst : Array[(String, String)]) -> Unit {
        if i == rule.body.length() {
          found.push(rule.head.terms.map(t => {
            if !t.has_prefix("$") { return t }
            for pair in subst { if pair.0 == t { return pair.1 } }
            abort("unsafe head in generated rule")
          }))
          return
        }
        let atom = rule.body[i]
        let rows = match rel.get(atom.predicate) { Some(r) => r.copy(); None => [] }
        for row in rows {
          let scope = subst.copy()
          let mut ok = true
          for k, t in atom.terms {
            if !t.has_prefix("$") {
              if t != row[k] { ok = false; break }
              continue
            }
            let mut seen = false
            for pair in scope {
              if pair.0 == t {
                seen = true
                if pair.1 != row[k] { ok = false }
                break
              }
            }
            if !ok { break }
            if !seen { scope.push((t, row[k])) }
          }
          if ok { search(i + 1, scope) }
        }
      }
      search(0, [])
      for row in found { if add(rule.head.predicate, row) { changed = true } }
    }
  }
  rel
}

fn assert_matches(db : Database, rules : ReadOnlyArray[Rule], edb : Array[Fact], context : String) -> Unit raise {
  let expected = naive_closure(rules, edb)
  guard db.snapshot() is Object(actual) else { fail("snapshot is not an object") }
  for name, rows in expected {
    guard actual.get(name) is Some(_) else { fail("\{context}: missing predicate \{name}") }
    ignore(rows)
  }
  for name, json in actual {
    let want = match expected.get(name) {
      Some(rows) => Json::array(sorted_rows(rows.iter()).map(row_json))
      None => Json::array([])
    }
    if json != want { fail("\{context}: relation \{name}\n  got  \{json.stringify()}\n  want \{want.stringify()}") }
    // The query API must agree with the snapshot.
    let arity = db.arities[name]
    let all = db.query({ predicate: name, terms: ReadOnlyArray::makei(arity, i => "$v\{i}") })
    if Json::array(all.map(row_json)) != json { fail("\{context}: query(\{name}) disagrees with snapshot") }
  }
}

test "randomized incremental closure equals naive recomputation" {
  let rng = Rng::{ state: 0x9E3779B97F4A7C15UL }
  for program in 0..<300 {
    let rules = ReadOnlyArray::makei(1 + rng.below(5), _ => random_rule(rng))
    let edb : Array[Fact] = []
    let in_edb : Map[String, Unit] = Map([])
    for _ in 0..<rng.below(12) {
      let f = random_fact(rng)
      if !in_edb.contains(fact_key(f)) { in_edb[fact_key(f)] = (); edb.push(f) }
    }
    let db = Database::new(rules, ro(edb)) catch { e => fail("program \{program}: \{e}") }
    assert_matches(db, rules, edb, "program \{program} initial")
    for step in 0..<8 {
      // Remove a random subset of current inputs, add fresh facts, never overlapping.
      let remove : Array[Fact] = []
      let keep : Array[Fact] = []
      for f in edb { if rng.below(3) == 0 { remove.push(f) } else { keep.push(f) } }
      let add : Array[Fact] = []
      let taken : Map[String, Unit] = Map([])
      for f in edb { taken[fact_key(f)] = () }
      for _ in 0..<rng.below(5) {
        let f = random_fact(rng)
        if !taken.contains(fact_key(f)) { taken[fact_key(f)] = (); add.push(f) }
      }
      db.update(add=ro(add), remove=ro(remove)) catch { e => fail("program \{program} step \{step}: \{e}") }
      edb.clear()
      edb.push_iter(keep.iter())
      edb.push_iter(add.iter())
      assert_matches(db, rules, edb, "program \{program} step \{step}")
    }
  }
}

test "query uses constants, bound columns and repeated variables" {
  let db = Database::new(path_rules(), [
    fact("e", ["a", "b"]), fact("e", ["b", "c"]), fact("e", ["c", "a"]), fact("e", ["c", "d"]),
  ])
  assert_true(db.query(atom("p", ["a", "$y"])) == [["a", "a"], ["a", "b"], ["a", "c"], ["a", "d"]])
  assert_true(db.query(atom("p", ["$x", "d"])) == [["a", "d"], ["b", "d"], ["c", "d"]])
  assert_true(db.query(atom("p", ["$x", "$x"])) == [["a", "a"], ["b", "b"], ["c", "c"]])
  assert_true(db.query(atom("p", ["d", "$y"])) == [])
  assert_true(db.contains(fact("p", ["b", "a"])) && !db.is_input(fact("p", ["b", "a"])))
  assert_true(db.is_input(fact("e", ["c", "d"])))
  assert_true(db.predicates() == ["e", "p"])
  db.update(remove=[fact("e", ["c", "a"])], add=[])
  assert_true(db.query(atom("p", ["$x", "$x"])) == [])
  assert_true(!db.contains(fact("p", ["b", "a"])))
  let unknown = try { ignore(db.query(atom("zzz", []))); false } catch { Invalid(_) => true }
  let arity = try { ignore(db.query(atom("p", ["a"]))); false } catch { Invalid(_) => true }
  assert_true(unknown && arity)
}
