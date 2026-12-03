import { App } from './app';
import { setupEmbed } from './embed';
import './styles.css';

const canvas = document.createElement('canvas');
canvas.className = 'stage';
document.body.appendChild(canvas);
setupEmbed(canvas);
try {
  new App(canvas);
} catch (e) {
  canvas.remove();
  const box = document.createElement('div');
  box.className = 'fatal';
  box.innerHTML = '<h1>这个浏览器无法运行翰墨</h1><p></p>';
  box.querySelector('p')!.textContent = `需要 WebGL2。${e instanceof Error ? e.message : String(e)}`;
  document.body.appendChild(box);
}
