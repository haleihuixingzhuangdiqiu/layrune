import { createInterface } from 'node:readline/promises';
import { Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import { join, dirname } from 'node:path';
import { createPlatform } from '../server.mjs';
if(!process.stdin.isTTY){console.error('Use an interactive terminal. Credentials must not be supplied as arguments or logs.');process.exit(1);}
let muted=false;const output=new Writable({write(chunk,encoding,callback){if(!muted)process.stdout.write(chunk,encoding);callback();}});const rl=createInterface({input:process.stdin,output,terminal:true});
let app;try{const email=await rl.question('Administrator email / 管理员邮箱: ');process.stdout.write('Password (12+ characters, hidden) / 密码（隐藏输入）: ');muted=true;const password=await rl.question('');muted=false;process.stdout.write('\n');const root=dirname(dirname(fileURLToPath(import.meta.url)));const environment=process.env.FIGMAN_ENV||'test';app=createPlatform({dataDir:process.env.FIGMAN_DATA_DIR||join(root,'.data'),environment,publicOrigin:process.env.FIGMAN_PUBLIC_ORIGIN||null});await app.bootstrapAdmin(email,password);console.log('Administrator created. / 管理员已创建。');}catch{console.error('Could not create administrator. Check account uniqueness, email, password length, and environment. / 创建失败，请检查邮箱、密码长度、账号是否重复及环境配置。');process.exitCode=1;}finally{rl.close();if(app)await app.close();}
