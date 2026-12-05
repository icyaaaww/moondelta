/// Rule atom. Terms beginning with `$` are variables.
pub(all) struct Atom {
  predicate : String
  terms : ReadOnlyArray[String]
}

pub(all) struct Rule {
  head : Atom
  body : ReadOnlyArray[Atom]
}

pub(all) struct Fact {
  predicate : String
  values : ReadOnlyArray[String]
}

pub(all) suberror InputError {
  Invalid(String)
}

pub extend InputError with Show::{to_string, output}

pub impl Show for InputError with fn output(self, logger) {
  let Invalid(message) = self
  logger.write_string(message)
}

type Row = ReadOnlyArray[String]
type Store = Map[String, Map[Row, Unit]]
type Bindings = Map[String, String]

// A closure relation keeps its row set plus one hash index per column
// (value -> rows having that value), so joins can look up bound arguments.
priv struct Relation {
  rows : Map[Row, Unit]
  cols : Array[Map[String, Map[Row, Unit]]]
}

type Closure = Map[String, Relation]

pub struct Database {
  priv arities : Map[String, Int]
  priv edb : Store
  priv closure : Closure
  priv by_body : Map[String, Array[(Rule, Int)]]
  priv by_head : Map[String, Array[Rule]]
}

fn put(store : Store, name : String, row : Row) -> Unit {
  store.get_or_init(name, () => Map([]))[row] = ()
}

fn has(store : Store, name : String, row : Row) -> Bool {
  store.get(name) is Some(rows) && rows.contains(row)
}

fn rel_put(closure : Closure, name : String, row : Row) -> Unit {
  let rel = closure.get_or_init(name, () => { rows: Map([]), cols: Array::makei(row.length(), _ => Map([])) })
  if rel.rows.contains(row) { return }
  rel.rows[row] = ()
  for i, value in row { rel.cols[i].get_or_init(value, () => Map([]))[row] = () }
}

fn rel_remove(closure : Closure, name : String, row : Row) -> Unit {
  guard closure.get(name) is Some(rel) && rel.rows.contains(row) else { return }
  rel.rows.remove(row)
  for i, value in row {
    guard rel.cols[i].get(value) is Some(bucket) else { continue }
    bucket.remove(row)
    if bucket.is_empty() { rel.cols[i].remove(value) }
  }
}

fn rel_has(closure : Closure, name : String, row : Row) -> Bool {
  closure.get(name) is Some(rel) && rel.rows.contains(row)
}

fn register_arity(schema : Map[String, Int], name : String, size : Int) -> Unit raise InputError {
  guard name != "" else { raise Invalid("empty predicate name") }
  match schema.get(name) {
    None => schema[name] = size
    Some(n) if n != size => raise Invalid("arity mismatch for \{name}: expected \{n}, got \{size}")
    _ => ()
  }
}

fn check_fact(schema : Map[String, Int], fact : Fact) -> Unit raise InputError {
  register_arity(schema, fact.predicate, fact.values.length())
  for term in fact.values {
    if term.has_prefix("$") { raise Invalid("variable in EDB fact: \{term}") }
  }
}

/// Construct the least closure from validated ground EDB facts.
pub fn Database::new(rules : ReadOnlyArray[Rule], facts : ReadOnlyArray[Fact]) -> Database raise InputError {
  let db : Database = { arities: Map([]), edb: Map([]), closure: Map([]), by_body: Map([]), by_head: Map([]) }
  let seed : Store = Map([])
  for rule in rules {
    let bound : Map[String, Unit] = Map([])
    for i, atom in rule.body {
      register_arity(db.arities, atom.predicate, atom.terms.length())
      for term in atom.terms { if term.has_prefix("$") { bound[term] = () } }
      db.by_body.get_or_init(atom.predicate, () => []).push((rule, i))
    }
    let head = rule.head
    register_arity(db.arities, head.predicate, head.terms.length())
    for term in head.terms {
      if term.has_prefix("$") && !bound.contains(term) { raise Invalid("unbound head variable: \{term}") }
    }
    db.by_head.get_or_init(head.predicate, () => []).push(rule)
    if rule.body.length() == 0 { put(seed, head.predicate, head.terms) }
  }
  for f in facts {
    check_fact(db.arities, f)
    if has(db.edb, f.predicate, f.values) { raise Invalid("duplicate initial fact in \{f.predicate}") }
    put(db.edb, f.predicate, f.values)
    put(seed, f.predicate, f.values)
  }
  db.expand(seed, None)
  db
}

// A successful match only copies bindings when it introduces a new variable.
fn unify(terms : Row, row : Row, env : Bindings) -> Bindings? {
  let mut result = env
  let mut copied = false
  for i, term in terms {
    if term.has_prefix("$") {
      match result.get(term) {
        None => {
          if !copied { result = env.copy(); copied = true }
          result[term] = row[i]
        }
        Some(value) if value != row[i] => return None
        _ => ()
      }
    } else if term != row[i] { return None }
  }
  Some(result)
}

// Smallest candidate row set for an atom under the current bindings, using the
// column index of every constant or already-bound variable. None means no row
// can match, which lets a conjunction fail before enumerating anything.
fn lookup(all : Closure, atom : Atom, env : Bindings) -> Map[Row, Unit]? {
  guard all.get(atom.predicate) is Some(rel) else { return None }
  let mut best = rel.rows
  for i, term in atom.terms {
    let key = if term.has_prefix("$") {
      match env.get(term) {
        Some(value) => value
        None => continue
      }
    } else {
      term
    }
    guard rel.cols[i].get(key) is Some(rows) else { return None }
    if rows.length() < best.length() { best = rows }
  }
  if best.is_empty() { None } else { Some(best) }
}

// Join the pending body atoms against the closure. At every level the atom with
// the fewest index candidates is expanded next (greedy, binding-aware order).
// Returning true from visit short-circuits an existential support check.
fn join(body : ReadOnlyArray[Atom], all : Closure, pending : Array[Bool], left : Int, env : Bindings, visit : (Bindings) -> Bool) -> Bool {
  if left == 0 { return visit(env) }
  let mut pick = -1
  let mut pick_rows : Map[Row, Unit] = Map([])
  for i, atom in body {
    if !pending[i] { continue }
    guard lookup(all, atom, env) is Some(rows) else { return false }
    if pick < 0 || rows.length() < pick_rows.length() {
      pick = i
      pick_rows = rows
    }
  }
  pending[pick] = false
  let terms = body[pick].terms
  for row in pick_rows.keys() {
    if unify(terms, row, env) is Some(next) && join(body, all, pending, left - 1, next, visit) {
      pending[pick] = true
      return true
    }
  }
  pending[pick] = true
  false
}

// One body occurrence comes from the frontier. Other occurrences read a stable closure.
fn Database::fire(self : Database, delta : Store, emit : (String, Row) -> Unit) -> Unit {
  for name, rows in delta {
    guard self.by_body.get(name) is Some(uses) else { continue }
    for (rule, pivot) in uses {
      for row in rows.keys() {
        guard unify(rule.body[pivot].terms, row, Map([])) is Some(env) else { continue }
        let pending = Array::make(rule.body.length(), true)
        pending[pivot] = false
        ignore(join(rule.body, self.closure, pending, rule.body.length() - 1, env, bindings => {
          let head = rule.head
          emit(head.predicate, head.terms.map(t => if t.has_prefix("$") { bindings[t] } else { t }))
          false
        }))
      }
    }
  }
}

fn Database::expand(self : Database, seed : Store, restrict : Store?) -> Unit {
  let mut delta = seed
  while !delta.is_empty() {
    for name, rows in delta { for row in rows.keys() { rel_put(self.closure, name, row) } }
    let next : Store = Map([])
    self.fire(delta, (name, row) => {
      if !rel_has(self.closure, name, row) && !(restrict is Some(candidates) && !has(candidates, name, row)) { put(next, name, row) }
    })
    delta = next
  }
}

fn Database::supported(self : Database, name : String, row : Row) -> Bool {
  guard self.by_head.get(name) is Some(rules) else { return false }
  for rule in rules {
    guard unify(rule.head.terms, row, Map([])) is Some(env) else { continue }
    let pending = Array::make(rule.body.length(), true)
    if join(rule.body, self.closure, pending, rule.body.length(), env, _ => true) { return true }
  }
  false
}

fn Database::retract(self : Database, removals : ReadOnlyArray[Fact]) -> Unit {
  let candidates : Store = Map([])
  let mut delta : Store = Map([])
  for f in removals {
    self.edb[f.predicate].remove(f.values)
    put(candidates, f.predicate, f.values)
    put(delta, f.predicate, f.values)
  }
  // Discover dependencies against the *old* closure before any candidate disappears.
  while !delta.is_empty() {
    let next : Store = Map([])
    self.fire(delta, (name, row) => {
      if !has(self.edb, name, row) && !has(candidates, name, row) {
        put(candidates, name, row)
        put(next, name, row)
      }
    })
    delta = next
  }
  for name, rows in candidates { for row in rows.keys() { rel_remove(self.closure, name, row) } }
  // Ground heads to candidates. Nothing in a removed cycle can justify itself here.
  let seed : Store = Map([])
  for name, rows in candidates {
    for row in rows.keys() { if self.supported(name, row) { put(seed, name, row) } }
  }
  self.expand(seed, Some(candidates))
}

/// Apply one atomic batch. Validate against the old EDB, not derived membership.
pub fn Database::update(self : Database, add~ : ReadOnlyArray[Fact], remove~ : ReadOnlyArray[Fact]) -> Unit raise InputError {
  let schema = self.arities.copy()
  let seen : Store = Map([])
  for f in remove {
    check_fact(schema, f)
    if !has(self.edb, f.predicate, f.values) { raise Invalid("missing EDB fact in \{f.predicate}") }
    if has(seen, f.predicate, f.values) { raise Invalid("duplicate removal in \{f.predicate}") }
    put(seen, f.predicate, f.values)
  }
  for f in add {
    check_fact(schema, f)
    if has(seen, f.predicate, f.values) || has(self.edb, f.predicate, f.values) { raise Invalid("duplicate or overlapping addition in \{f.predicate}") }
    put(seen, f.predicate, f.values)
  }
  self.arities.merge_in_place(schema)
  if remove.length() > 0 { self.retract(remove) }
  let seed : Store = Map([])
  for f in add {
    put(self.edb, f.predicate, f.values)
    if !rel_has(self.closure, f.predicate, f.values) { put(seed, f.predicate, f.values) }
  }
  self.expand(seed, None)
}
