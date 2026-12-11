import {execFileSync} from 'node:child_process';
import {mkdirSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';

const project = path.dirname(fileURLToPath(import.meta.url));
const dest = path.resolve(process.argv[2] || path.join(project, 'dist/harbor'));
mkdirSync(dest, {recursive:true});
function run(command, args) {
  execFileSync(command, args, {cwd:project, stdio:'inherit'});
}
run('python3', ['sound.py', 'public']);
const remotion = path.join(project,'node_modules/.bin/remotion');
const browser = process.env.REMOTION_BROWSER_EXECUTABLE;
const browserArgs = browser ? ['--browser-executable',browser] : [];
for (const [composition,file] of [['Launch','fox-ferry-launch.mp4'],['Teaser','fox-ferry-teaser.mp4']]) {
  run(remotion,['render','film.jsx',composition,path.join(dest,file),'--codec=h264','--crf=16',
    '--concurrency=4','--audio-bitrate=192k', ...browserArgs]);
}
run('ffmpeg',['-hide_banner','-loglevel','error','-y','-ss','14.3','-i',
  path.join(dest,'fox-ferry-launch.mp4'),'-frames:v','1','-q:v','2',path.join(dest,'fox-ferry-poster.jpg')]);
