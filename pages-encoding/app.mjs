const by=id=>document.getElementById(id);let cases=[],index=0;
const formats={I:[["imm[11:0]",12],["rs1",5],["funct3",3],["rd",5],["opcode",7]],R:[["funct7",7],["rs2",5],["rs1",5],["funct3",3],["rd",5],["opcode",7]],B:[["imm[12]",1],["imm[10:5]",6],["rs2",5],["rs1",5],["funct3",3],["imm[4:1]",4],["imm[11]",1],["opcode",7]]};
function el(tag,value){const e=document.createElement(tag);e.textContent=value;return e}
function show(i){const r=cases[i];if(!r)return;index=i;by("case").value=String(i);by("status").textContent=`Example ${i+1} of ${cases.length} · ${r.format}-type · native assembler receipt`;
 by("instruction").textContent=r.line;let p=0;
 by("fields").replaceChildren(...formats[r.format].map(([label,width])=>{const c=document.createElement("div");c.className="field";c.append(el("span",label),el("strong",r.bits.slice(p,p+width)));p+=width;return c}));
 by("bytes").replaceChildren(...r.littleEndian.map(b=>el("span",b)));by("word").textContent="word: 0x"+r.word;
 by("comment").textContent=r.format==="B"?"Branch displacement bits are split across the word; offset bit 0 is implicit.":"Fields are shown in word-bit order, from bit 31 down to bit 0.";
 by("receipt").textContent=JSON.stringify(r,null,2);by("prev").disabled=i===0;by("next").disabled=i===cases.length-1;
}
try{const r=await fetch("cases.json");if(!r.ok)throw Error("Missing native bytes");cases=await r.json();if(cases.length!==8)throw Error("Incomplete receipts");by("case").replaceChildren(...cases.map((r,i)=>{const o=el("option",r.line);o.value=String(i);return o;}));by("case").addEventListener("change",e=>show(Number(e.target.value)));by("prev").addEventListener("click",()=>show(index-1));by("next").addEventListener("click",()=>show(index+1));by("reset").addEventListener("click",()=>show(0));show(0);
}catch(e){by("status").textContent="Native receipts unavailable. Reload to retry.";for(const id of ["case","prev","next","reset"])by(id).disabled=true;throw e}
