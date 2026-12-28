// A real Postgres engine (PGlite) behind the pg Pool interface, and no mail
const M=require('module'),o=M._load;const {PGlite}=require('@electric-sql/pglite');const db=new PGlite();
// The test people own extra names, to see that block in the profile
const names="INSERT INTO user_aliases SELECT n||'_'||o,o FROM unnest(ARRAY['iosuser','androiduser']) o,unnest(ARRAY['one','two','three','four','five','six','seven']) n ON CONFLICT DO NOTHING";
class Pool{on(){}async query(q,p){if(!p){const r=await db.exec(q);if(q.includes('CREATE TABLE IF NOT EXISTS user_aliases'))await db.exec(names);return{rows:r.at(-1)?.rows||[]}}const r=await db.query(q,p);return{rows:r.rows,rowCount:r.affectedRows??r.rows.length}}}
M._load=function(r,...a){return r==='pg'?{Pool}:o.call(this,r,...a)};
