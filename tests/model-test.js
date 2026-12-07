// Run: node tests/model-test.js
const fs = require("fs"), path = require("path"), vm = require("vm"), assert = require("assert")
const ctx = {}
vm.createContext(ctx)
vm.runInContext(fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8"), ctx)

// vm objects live in another realm; copy into a host object for deepStrictEqual
const split = (s) => ({ ...ctx.splitHttpStatus(s) })

// splitHttpStatus — curl runs with -w "\n%{http_code}"
assert.deepStrictEqual(split('{"data":{"version":"8.4.0"}}\n200'),
  { body: '{"data":{"version":"8.4.0"}}', status: 200 })
// wrong token: HTTP 401 with an empty body (curl still exits 0)
assert.deepStrictEqual(split("\n401"), { body: "", status: 401 })
// pretty-printed body keeps its own trailing newline
assert.deepStrictEqual(split('{\n  "data": null\n}\n200'),
  { body: '{\n  "data": null\n}', status: 200 })
// transport failure: no status line at all
assert.deepStrictEqual(split(""), { body: "", status: 0 })

console.log("ok - splitHttpStatus")
