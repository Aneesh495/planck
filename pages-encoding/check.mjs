import assert from "node:assert/strict";
import fs from "node:fs";
import {chromium} from "playwright";
const base=process.argv[2]||"http://127.0.0.1:8039/";
const rows=JSON.parse(fs.readFileSync("build-encoding/cases.json"));
const words=[0x00700293,0xffd00313,0x006283b3,0x40628433,0x0062c4b3,0x00628463,0x00140413,0x007404b3];
assert.deepEqual(rows.map(r=>parseInt(r.word,16)),words);
for(let i=0;i<rows.length;i++){const b=Buffer.alloc(4);b.writeUInt32LE(words[i]);assert.deepEqual(rows[i].littleEndian,[...b].map(x=>x.toString(16).padStart(2,"0")));assert.equal(rows[i].bits,words[i].toString(2).padStart(32,"0"));}
const browser=await chromium.launch({headless:true});
for(const viewport of [{width:1280,height:800},{width:360,height:780}]){
 const page=await browser.newPage({viewport});const errors=[];page.on("pageerror",e=>errors.push(e.message));await page.goto(base);
 await page.getByText("Example 1 of 8 · I-type · native assembler receipt",{exact:true}).waitFor();assert.deepEqual(await (await page.request.get(new URL("cases.json",base).href)).json(),rows);
 for(let i=0;i<8;i++){
  await page.locator("#case").selectOption({value:String(i)});await page.getByText(`Example ${i+1} of 8 · ${rows[i].format}-type · native assembler receipt`,{exact:true}).waitFor();
  assert.equal(await page.locator("#instruction").textContent(),rows[i].line);assert.equal((await page.locator("#fields strong").allTextContents()).join(""),rows[i].bits);
  assert.deepEqual(await page.locator("#bytes span").allTextContents(),rows[i].littleEndian);
 }
 assert(await page.getByRole("button",{name:"Next"}).isDisabled());await page.getByRole("button",{name:"Reset"}).click();await page.getByText("Example 1 of 8 · I-type · native assembler receipt",{exact:true}).waitFor();
 assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));assert.deepEqual(errors,[]);await page.close();
}
await browser.close();console.log("Eight exact native instruction words, every bit and byte, selection/reset, desktop/mobile verified.");
