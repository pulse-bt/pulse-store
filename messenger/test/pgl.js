// A real Postgres engine (PGlite) behind the pg Pool interface, and no mail
const M=require('module'),o=M._load;const {PGlite}=require('@electric-sql/pglite');const db=new PGlite();
class Pool{on(){}async query(q,p){if(!p){const r=await db.exec(q);return{rows:r.at(-1)?.rows||[]}}const r=await db.query(q,p);return{rows:r.rows,rowCount:r.affectedRows??r.rows.length}}}
M._load=function(r,...a){return r==='pg'?{Pool}:o.call(this,r,...a)};
