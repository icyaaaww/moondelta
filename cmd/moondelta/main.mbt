fn main {
  let args = @env.args()
  guard args is [_, path] else {
    eprintln("usage: moondelta <program.json>")
    @sys.exit(2)
    return
  }
  try {
    let output = @engine.run_json(@fs.read_file_to_string(path))
    println(output.stringify())
  } catch {
    error => {
      eprintln("moondelta: \{error}")
      @sys.exit(1)
    }
  }
}
