fn atom(p : String, terms : ReadOnlyArray[String]) -> Atom { { predicate: p, terms } }
fn fact(p : String, values : ReadOnlyArray[String]) -> Fact { { predicate: p, values } }

fn path_rules() -> ReadOnlyArray[Rule] {
  [
    { head: atom("p", ["$x", "$y"]), body: [atom("e", ["$x", "$y"])] },
    { head: atom("p", ["$x", "$z"]), body: [atom("p", ["$x", "$y"]), atom("p", ["$y", "$z"])] },
  ]
}

fn relation(db : Database, name : String) -> Json {
  guard db.snapshot() is Object(o) else { panic() }
  o[name]
}

test "diamond: remove one witness, then the last" {
  let ab = fact("e", ["a", "b"])
  let ac = fact("e", ["a", "c"])
  let bd = fact("e", ["b", "d"])
  let cd = fact("e", ["c", "d"])
  let db = Database::new(path_rules(), [ab, ac, bd, cd])
  db.update(remove=[bd], add=[])
  assert_true(relation(db, "p") == [["a", "b"], ["a", "c"], ["a", "d"], ["c", "d"]])
  db.update(remove=[cd], add=[])
  assert_true(relation(db, "p") == [["a", "b"], ["a", "c"]])
}

test "mutual recursion loses its last external support" {
  let seed = fact("seed", [])
  let rules : ReadOnlyArray[Rule] = [
    { head: atom("a", []), body: [atom("seed", [])] },
    { head: atom("b", []), body: [atom("a", [])] },
    { head: atom("a", []), body: [atom("b", [])] },
  ]
  let db = Database::new(rules, [seed])
  assert_true(db.snapshot() == { "a": [[]], "b": [[]], "seed": [[]] })
  db.update(remove=[seed], add=[])
  assert_true(db.snapshot() == { "a": [], "b": [], "seed": [] })
}

test "two new delta body positions and transitive join rounds" {
  let db = Database::new(path_rules(), [fact("e", ["a", "b"])])
  db.update(add=[fact("e", ["b", "c"]), fact("e", ["c", "d"])], remove=[])
  assert_true(relation(db, "p") == [["a", "b"], ["a", "c"], ["a", "d"], ["b", "c"], ["b", "d"], ["c", "d"]])
}

test "EDB ownership overlaps derived facts, including empty-body rules" {
  let constant = fact("p", ["c"])
  let db = Database::new([
    { head: atom("p", ["c"]), body: [] },
    { head: atom("q", ["$x"]), body: [atom("p", ["$x"])] },
  ], [])
  let q = fact("q", ["c"])
  db.update(add=[constant, q], remove=[])
  db.update(add=[], remove=[constant, q])
  assert_true(db.snapshot() == { "p": [["c"]], "q": [["c"]] })
}

test "invalid batches leave EDB, derived rows and predicate schema unchanged" {
  let e = fact("e", ["x", "y"])
  let db = Database::new(path_rules(), [e])
  let before = db.snapshot()
  let rejected = try {
    db.update(remove=[e], add=[fact("new", []), fact("new", [])])
    false
  } catch { Invalid(_) => true }
  assert_true(rejected && db.snapshot() == before)
  let missing = try {
    db.update(remove=[fact("p", ["x", "y"])], add=[])
    false
  } catch { Invalid(_) => true }
  assert_true(missing && db.snapshot() == before)
  db.update(remove=[e], add=[fact("new", ["x"])])
  assert_true(db.snapshot() == { "e": [], "p": [], "new": [["x"]] })
}

test "strict schemas and safe rule heads" {
  let bad = [
    (
      #|{"version":1,"version":1,"facts":[],"rules":[],"updates":[]}
    ),
    (
      #|{"version":1.0,"facts":[],"rules":[],"updates":[]}
    ),
    (
      #|{"version":1,"facts":[["p","$v"]],"rules":[],"updates":[]}
    ),
    (
      #|{"version":1,"facts":[["p"]],"rules":[{"head":["p","c"],"body":[]}],"updates":[]}
    ),
    (
      #|{"version":1,"facts":[],"rules":[{"head":["p","$v"],"body":[]}],"updates":[]}
    ),
    (
      #|{"version":1,"facts":[["p"],["p"]],"rules":[],"updates":[]}
    ),
    (
      #|{"version":1,"rules":[],"facts":[["p"]],"updates":[{"label":"same","add":[["p"]],"remove":[["p"]]}]}
    ),
    (
      #|{"version":1,"facts":[],"rules":[],"updates":[],"extra":null}
    ),
    (
      #|{"version":1,"rules":[],"facts":[["p",3]],"updates":[]}
    ),
    (
      #|{"version":1,"rules":[],"facts":[],"updates":[{"label":"incomplete","add":[]}]}
    ),
  ]
  for input in bad {
    let rejected = try { ignore(run_json(input)); false } catch { _ => true }
    assert_true(rejected, msg=input)
  }
}
