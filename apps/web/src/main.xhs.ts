// The entry of the 小红书 小工具 build (vite.xhs.config.ts): the same app, started once the
// container's storage has been read. index.xhs.html shows a line of text until then.
import './host/xhs-shims';
import { App } from './app';
import { host } from './host';
import './styles.css';

function start() {
  const waiting = document.getElementById('boot');
  const canvas = document.createElement('canvas');
  canvas.className = 'stage';
  document.body.appendChild(canvas);
  try {
    new App(canvas);
    // Once the first frame is up.
    requestAnimationFrame(() => requestAnimationFrame(() => waiting?.remove()));
  } catch (e) {
    canvas.remove();
    waiting?.remove();
    const box = document.createElement('div');
    box.className = 'fatal';
    box.innerHTML = '<h1>这台设备暂时无法运行翰墨</h1><p></p>';
    box.querySelector('p')!.textContent = `需要 WebGL2。${e instanceof Error ? e.message : String(e)}`;
    document.body.appendChild(box);
  }
}

void host.ready.then(start);
