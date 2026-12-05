fn obj(j : Json, keys : ReadOnlyArray[String]) -> Map[String, Json] raise InputError {
  guard j is Object(m) else { raise Invalid("expected an object") }
  for key in keys { if !m.contains(key) { raise Invalid("missing field: \{key}") } }
  guard m.length() == keys.length() else { raise Invalid("unknown object field") }
  m
}

fn arr(j : Json) -> Array[Json] raise InputError {
  guard j is Array(a) else { raise Invalid("expected an array") }
  a
}

fn str(j : Json) -> String raise InputError {
  guard j is String(s) else { raise Invalid("expected a string") }
  s
}

fn atom_from(j : Json) -> Atom raise InputError {
  let fields = arr(j)
  guard fields.length() > 0 else { raise Invalid("atom needs a predicate") }
  { predicate: str(fields[0]), terms: ReadOnlyArray::makei(fields.length() - 1, i => str(fields[i + 1])) }
}

fn facts_from(j : Json) -> ReadOnlyArray[Fact] raise InputError {
  let facts = arr(j)
  ReadOnlyArray::makei(facts.length(), i => {
    let a = atom_from(facts[i])
    { predicate: a.predicate, values: a.terms }
  })
}

// Compare Unicode scalar values, not UTF-16 code units or encoded JSON text.
fn string_order(a : String, b : String) -> Int {
  let ai = a.iter()
  let bi = b.iter()
  while true {
    match (ai.next(), bi.next()) {
      (None, None) => return 0
      (None, _) => return -1
      (_, None) => return 1
      (Some(x), Some(y)) if x != y => return x.compare(y)
      _ => ()
    }
  }
  0
}

fn row_order(a : Row, b : Row) -> Int {
  for i, x in a {
    let cmp = string_order(x, b[i])
    if cmp != 0 { return cmp }
  }
  0
}

fn sorted_rows(rows : Iter[Row]) -> Array[Row] {
  let sorted = rows.to_array()
  sorted.sort_by(row_order)
  sorted
}

fn row_json(row : Row) -> Json {
  Json::array(row.iter().map(Json::string).to_array())
}

/// Snapshot as JSON, including known empty relations, with sorted predicates and rows.
pub fn Database::snapshot(self : Database) -> Json {
  let out : Map[String, Json] = Map([])
  for name in self.predicates() {
    match self.closure.get(name) {
      None => out[name] = Json::array([])
      Some(rel) => out[name] = Json::array(sorted_rows(rel.rows.keys()).map(row_json))
    }
  }
  Json::object(out)
}

/// All predicates declared so far by rules, facts or updates, sorted.
pub fn Database::predicates(self : Database) -> Array[String] {
  let names = self.arities.keys().to_array()
  names.sort_by(string_order)
  names
}

/// Whether the fact is currently true (explicit input or derived).
pub fn Database::contains(self : Database, fact : Fact) -> Bool {
  rel_has(self.closure, fact.predicate, fact.values)
}

/// Whether the fact is currently an explicit input (EDB) fact.
pub fn Database::is_input(self : Database, fact : Fact) -> Bool {
  has(self.edb, fact.predicate, fact.values)
}

/// Rows of the current closure matching a pattern. Terms beginning with `$`
/// are variables (repeated variables must agree); other terms are constants.
/// Uses the column indexes; result rows are unique and sorted. An unknown
/// predicate or an arity mismatch raises `InputError`.
pub fn Database::query(self : Database, pattern : Atom) -> Array[ReadOnlyArray[String]] raise InputError {
  match self.arities.get(pattern.predicate) {
    None => raise Invalid("unknown predicate: \{pattern.predicate}")
    Some(n) if n != pattern.terms.length() =>
      raise Invalid("arity mismatch for \{pattern.predicate}: expected \{n}, got \{pattern.terms.length()}")
    _ => ()
  }
  guard lookup(self.closure, pattern, Map([])) is Some(rows) else { return [] }
  sorted_rows(rows.keys().filter(row => unify(pattern.terms, row, Map([])) is Some(_)))
}

/// Validate and execute a complete v1 JSON trace. No output is published on error.
pub fn run_json(input : String) -> Json raise {
  let j = @json.parse(input, reject_duplicate_keys=true, preserve_number_repr=true)
  let root = obj(j, ["version", "rules", "facts", "updates"])
  guard root["version"].stringify() == "1" else { raise InputError::Invalid("expected integer version 1") }
  let rule_list = arr(root["rules"])
  let rules = ReadOnlyArray::makei(rule_list.length(), i => {
    let r = obj(rule_list[i], ["head", "body"])
    let body = arr(r["body"])
    Rule::{ head: atom_from(r["head"]), body: ReadOnlyArray::makei(body.length(), k => atom_from(body[k])) }
  })
  let db = Database::new(rules, facts_from(root["facts"]))
  let changes = arr(root["updates"]).map(j => {
    let u = obj(j, ["label", "add", "remove"])
    let add = facts_from(u["add"])
    let remove = facts_from(u["remove"])
    for f in add { check_fact(db.arities, f) }
    for f in remove { check_fact(db.arities, f) }
    (str(u["label"]), add, remove)
  })
  let mut last = db.snapshot()
  let steps : Array[Json] = [{ "label": "initial", "relations": last }]
  for change in changes {
    let (label, add, remove) = change
    db.update(add~, remove~)
    last = db.snapshot()
    steps.push({ "label": Json::string(label), "relations": last })
  }
  { "version": 1, "steps": Json::array(steps), "final": last }
}
