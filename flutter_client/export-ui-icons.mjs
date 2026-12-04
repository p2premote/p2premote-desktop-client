import { mkdir, writeFile, readFile, copyFile } from 'node:fs/promises';
import { h } from 'vue';
import { renderToString } from '@vue/server-renderer';
import * as icons from '@element-plus/icons-vue';
import * as brands from 'simple-icons';

const target = new URL('./assets/icons/', import.meta.url);
await mkdir(target, { recursive: true });
for (const name of ['Monitor', 'Connection', 'Link', 'Setting', 'QuestionFilled', 'User', 'Lock', 'View', 'Hide', 'ArrowDown', 'Refresh', 'CopyDocument', 'Odometer', 'SwitchButton', 'MoreFilled']) {
  await writeFile(new URL(`${name}.svg`, target), await renderToString(h(icons[name])));
}
for (const [name, icon] of Object.entries({ android: brands.siAndroid, macos: brands.siApple, deepin: brands.siDeepin, linux: brands.siLinux, ubuntu: brands.siUbuntu })) {
  await writeFile(new URL(`${name}.svg`, target), `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="${icon.path}"/></svg>`);
}
const platform = await readFile(new URL('../src/components/DevicePlatformIcon.vue', import.meta.url), 'utf8');
for (const name of ['windows-11', 'windows-10', 'windows-7', 'windows', 'kylin', 'uos']) {
  const expression = new RegExp(`platform === '${name}'[^>]*>([\\s\\S]*?)<\\/svg>`);
  const content = platform.match(expression)[1];
  await writeFile(new URL(`${name}.svg`, target), `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${name === 'kylin' ? '0 0 16.7 16.7' : '0 0 24 24'}">${content}</svg>`);
}
for (const name of ['mstsc.png', 'rustdesk-tiny.png']) {
  await copyFile(new URL(`../src/assets/icons/${name}`, import.meta.url), new URL(name, target));
}
