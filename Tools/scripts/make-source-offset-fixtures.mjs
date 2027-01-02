#!/usr/bin/env node
// Writes down where Storyteller 3.0 says things are in every fixture book, for
// the two apps' parsers to be held to.
//
//   npm install --no-save @xmldom/xmldom@0.9 adm-zip@0.5
//   node Tools/scripts/make-source-offset-fixtures.mjs
//
// Storyteller 3.0 keeps a reading place as a number of characters into a
// chapter's file. This counts as it does, with the XML library it uses: the walk
// below is `characterCountFromNode` in its
// `applications/web/src/progress/characterCounts/fromNode.ts` (web-v3.0.1). So
// the numbers are the server's and not the apps' own, and the tests that read
// them (`SourceOffsetTests` and `SourceOffsetTest`) say whether `TextOffsetMap`
// agrees with it.
//
// For each chapter: the whole count; for some of its ids, the count of the first
// character in that element that is not blank; and for words all the way down it,
// the count of each.

import fs from "node:fs"
import path from "node:path"
import { createRequire } from "node:module"

const require = createRequire(path.join(process.cwd(), "package.json"))
const { DOMParser } = require("@xmldom/xmldom")
const AdmZip = require("adm-zip")

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..")
const folders = ["IssaEPUB", "IssaRender", "IssaPlayback", "IssaAsk"]
const out = path.join(root, "Packages/IssaRender/Tests/Fixtures/parity-source")
const MOST_PLACES = 40

const parse = (xml, type) =>
  new DOMParser({ onError: () => {} }).parseFromString(xml.charCodeAt(0) === 0xfeff ? xml.slice(1) : xml, type)

function counted(xml) {
  const body = parse(xml, "application/xhtml+xml").documentElement.getElementsByTagName("body").item(0)
  const places = {}
  const words = []
  let waiting = []
  let chars = 0
  let hidden = false
  const visit = (node) => {
    if (node.nodeType === 3) {
      const found = node.data.search(/[^ \t\r\n]/)
      if (found >= 0) {
        for (const id of waiting) places[id] ??= chars + found
        waiting = []
        if (!hidden) words.push([chars + found, node.data.slice(found).match(/^[^\s\u00a0]+/)?.[0] ?? ""])
      }
      chars += node.data.length
      return
    }
    if (node.nodeType !== 1) return
    const id = node.getAttribute("id")
    if (!node.childNodes.length) {
      // Something that is not a word comes first: whether the app draws it is
      // another question.
      waiting = []
      chars += 1
      return
    }
    const was = hidden
    hidden ||= ["script", "style", "title"].includes(node.nodeName.toLowerCase())
    if (id) waiting.push(id)
    for (const child of Array.from(node.childNodes)) visit(child)
    waiting = waiting.filter((one) => one !== id)
    hidden = was
  }
  for (const child of Array.from(body.childNodes)) visit(child)
  const some = (all) => all.filter((_, i) => i % Math.max(1, Math.ceil(all.length / MOST_PLACES)) === 0)
  return {
    length: chars,
    places: Object.fromEntries(some(Object.keys(places)).map((id) => [id, places[id]])),
    words: some(words.filter(([, word]) => word)).map(([at, word]) => ({ at, word })),
  }
}

fs.rmSync(out, { recursive: true, force: true })
fs.mkdirSync(out, { recursive: true })
for (const folder of folders) {
  const fixtures = path.join(root, "Packages", folder, "Tests/Fixtures")
  for (const name of fs.readdirSync(fixtures).filter((file) => file.endsWith(".epub")).sort()) {
    const zip = new AdmZip(path.join(fixtures, name))
    const read = (entry) => zip.getEntry(entry)?.getData().toString("utf8")
    const container = read("META-INF/container.xml")
    if (!container) continue
    const opfPath = parse(container, "text/xml").getElementsByTagName("rootfile").item(0).getAttribute("full-path")
    const opf = parse(read(opfPath), "text/xml")
    const all = (tag) => ["", "opf:"].flatMap((prefix) => Array.from(opf.getElementsByTagName(prefix + tag)))
    const items = Object.fromEntries(all("item").map((item) => [item.getAttribute("id"), item.getAttribute("href")]))
    const chapters = []
    for (const [spineIndex, ref] of all("itemref").entries()) {
      const href = path.posix.join(path.posix.dirname(opfPath), decodeURIComponent(items[ref.getAttribute("idref")] ?? ""))
      const xml = read(href)
      if (!xml || !/<body[\s>]/.test(xml)) continue
      chapters.push({ spineIndex, href, ...counted(xml) })
    }
    if (!chapters.length) continue
    const book = { epub: path.relative(root, path.join(fixtures, name)), chapters }
    fs.writeFileSync(path.join(out, `${folder}-${name.replace(/\.epub$/, "")}.json`), JSON.stringify(book) + "\n")
    console.log(folder, name, chapters.length, "chapters", chapters.reduce((n, c) => n + c.words.length, 0), "words")
  }
}
