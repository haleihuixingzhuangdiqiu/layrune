// Isolated Swift client integration fixture. Clock control is stdin-only, never an HTTP route.
import {createPlatform} from '../server.mjs';
import {createInterface} from 'node:readline';
let now=Date.parse('2026-10-14T00:00:00Z');
const app=createPlatform({dataDir:process.argv[2],clock:()=>now});
app.server.listen(0,'127.0.0.1',()=>process.stdout.write(`${app.server.address().port}\n`));
createInterface({input:process.stdin}).on('line',async line=>{if(line==='expire'){now+=600001;process.stdout.write('expired\n');}if(line==='stop'){await app.close();process.exit(0);}});
