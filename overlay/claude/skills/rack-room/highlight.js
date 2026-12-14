// Rack room syntax highlighter: YAML ([data-hl="yaml"]) and shell ([data-hl="bash"]).
// No external library. Paste inside <script>{ ... }</script> once, after the page script.
const esc=s=>s.replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;");
const sp=(c,t)=>'<span class="tk-'+c+'">'+t+'</span>';
function tok(s,re,fn){let o="",i=0,m;re.lastIndex=0;while((m=re.exec(s))){if(m[0]===""){re.lastIndex++;continue}o+=esc(s.slice(i,m.index))+fn(m);i=m.index+m[0].length}return o+esc(s.slice(i))}
const tpl=s=>tok(s,/\{\{.*?\}\}/g,m=>sp("t",esc(m[0])));
const vars=s=>tok(s,/\$\(|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/g,m=>sp("v",esc(m[0])));
function cut(l){let q="";for(let i=0;i<l.length;i++){const c=l[i];if(q){if(c===q)q="";continue}if(c==='"'||c==="'"){q=c;continue}if(c==="#"&&(i===0||/\s/.test(l[i-1])))return[l.slice(0,i),l.slice(i)]}return[l,""]}
const RY=/(\{\{.*?\}\})|('[^']*'|"[^"]*")|((?<=^|[\s{,\[])[A-Za-z0-9_.\/-]+(?=:(?:\s|$)))|((?<=[\s:\[,=])(?:\d+(?:\.\d+)*|true|false|null)(?=[\s,\]}]|$))|((?:\||>-?)(?=\s*$)|^\s*---\s*$)/g;
const RB=/("(?:[^"\\]|\\.)*")|('[^']*')|(\$\(|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?)|((?<=^|\s)--?[A-Za-z][\w-]*)|(\|\||&&|\||;)|((?<=^\s*|(?:\||&&|\$\()\s*)[a-z][\w.-]*)/g;
function bash(l){const[c,k]=cut(l);return tok(c,RB,m=>m[1]?sp("s",vars(m[1])):m[2]?sp("s",tpl(m[2])):m[3]?sp("v",esc(m[3])):m[4]?sp("f",esc(m[4])):m[5]?sp("p",esc(m[5])):sp("x",esc(m[6])))+(k?sp("c",esc(k)):"")}
function yaml(l){if(l.startsWith("$ "))return sp("p","$ ")+bash(l.slice(2));const[c,k]=cut(l);return tok(c,RY,m=>m[1]?sp("t",esc(m[1])):m[2]?sp("s",tpl(m[2])):m[3]?sp("k",esc(m[3])):m[4]?sp("n",esc(m[4])):sp("p",esc(m[5])))+(k?sp("c",esc(k)):"")}
try{document.querySelectorAll("[data-hl]").forEach(el=>{const f=el.dataset.hl==="bash"?bash:yaml;el.innerHTML=el.textContent.split("\n").map(f).join("\n")})}catch(e){}
