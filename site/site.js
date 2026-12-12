'use strict';

const $ = (selector, root = document) => root.querySelector(selector);
const all = (selector, root = document) => [...root.querySelectorAll(selector)];
const theme = $('.theme');
function setTheme(light) {
  document.documentElement.classList.toggle('light', light);
  $('use', theme).setAttribute('href', light ? 'icons.svg#moon' : 'icons.svg#sun');
  theme.setAttribute('aria-label', light ? '切换到深色' : '切换到浅色');
}
try { setTheme(localStorage.getItem('fasths-theme') === 'light'); } catch { setTheme(false); }
theme.addEventListener('click', () => {
  const light = !document.documentElement.classList.contains('light');
  setTheme(light);
  try { localStorage.setItem('fasths-theme', light ? 'light' : 'dark'); } catch {}
});

const menu = $('.menu');
function showMenu(open) {
  $('.links').classList.toggle('open', open);
  menu.setAttribute('aria-expanded', open);
  $('use', menu).setAttribute('href', open ? 'icons.svg#close' : 'icons.svg#menu');
}
document.addEventListener('click', e => {
  showMenu(menu.contains(e.target) && menu.getAttribute('aria-expanded') !== 'true');
});
document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && menu.getAttribute('aria-expanded') === 'true') {
    showMenu(false);
    menu.focus();
  }
});
const guide = document.body.classList.contains('guide');
const page = guide ? location.pathname.split('/').pop() : 'index.html';
const nav = all('.links a');
function highlightNav(href) {
  for (const link of nav) {
    if (link.getAttribute('href') === href) link.setAttribute('aria-current', href.includes('#') ? 'location' : 'page');
    else link.removeAttribute('aria-current');
  }
}
highlightNav(page);

for (const btn of all('[data-copy]')) {
  btn.innerHTML = '<svg aria-hidden="true"><use href="icons.svg#copy"/></svg><span aria-live="polite">复制</span>';
  let timeout;
  btn.addEventListener('click', async () => {
    const code = $('pre:not([hidden]) code', btn.closest('.code-block'));
    const label = $('span', btn);
    try {
      await navigator.clipboard.writeText(code.textContent);
      label.textContent = '已复制';
    } catch {
      const range = new Range();
      range.selectNodeContents(code);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      label.textContent = '请手动复制';
    }
    clearTimeout(timeout);
    timeout = setTimeout(() => { label.textContent = '复制'; }, 1900);
  });
}

function watchGuide() {
  const toc = $('.contents details');
  const wide = matchMedia('(min-width:861px)');
  toc.open = wide.matches;
  wide.addEventListener('change', () => { toc.open = wide.matches; });
  const links = all('nav a', toc);
  const sections = links.map(link => $(link.hash));
  const progress = $('.progress');
  let active = -1;
  function track() {
    const end = document.documentElement.scrollHeight - innerHeight;
    progress.style.transform = 'scaleX(' + Math.min(1, scrollY / end) + ')';
    let current = -1;
    sections.forEach((section, i) => {
      if (section.getBoundingClientRect().top < 150 || scrollY >= end - 1) current = i;
    });
    if (current === active) return;
    if (active >= 0) links[active].removeAttribute('aria-current');
    if (current >= 0) {
      links[current].setAttribute('aria-current', 'location');
      const box = $('.contents');
      const pos = links[current].getBoundingClientRect();
      if (wide.matches && (pos.bottom > innerHeight - 15 || pos.top < box.getBoundingClientRect().top)) {
        box.scrollTop += pos.top - box.getBoundingClientRect().top - box.clientHeight / 2;
      }
    }
    active = current;
  }
  addEventListener('scroll', track, { passive: true });
  addEventListener('resize', track);
  track();
}

function examples() {
  const windows = $('#win');
  const gpu = $('#gpu');
  const info = {
    hello: ['6765', $('#explain').textContent],
    cpu: ['333833500', 'parMap 让最多 4 个线程分别计算 1 到 1000 的平方。对结果求和时，编译器可以把映射和归约合并，省去中间数组。'],
    gpu: ['[7.0,10.0,15.0,22.0]', '在 Linux x86-64 或 WSL2 上，先用带 NVPTX 后端的 Clang 18+ 和 Python 3.9+ 构建 KUDA。withKUDA 自动选择计算能力 7.0 以上的 NVIDIA 显卡或 CPU，再将矩阵与自身相乘。']
  };
  for (const tab of all('.tabs button')) {
    tab.addEventListener('click', () => {
      for (const other of all('button', tab.parentElement)) {
        other.setAttribute('aria-pressed', other === tab);
        $('#' + other.getAttribute('aria-controls')).hidden = other !== tab;
      }
      const win = !windows.hidden;
      const [value, note] = info[$('pre:not([hidden])', $('.example')).id];
      $('#result').textContent = value;
      $('#explain').textContent = note;
      $('#windows-note').hidden = !win;
      $('#shell-name').textContent = win ? 'PowerShell' : 'Shell';
      $('#run').textContent = win
        ? (gpu.hidden ? '.\\bin\\fhs.exe -O2 hello.hs -o hello.exe\n.\\hello.exe' : '# KUDA 需要 Linux 或 WSL2 环境')
        : (gpu.hidden ? '' : 'make kuda\n') + 'bin/fhs -O2 hello.hs -o hello\n./hello';
    });
  }
}

// Median FP32 matmul times in ms from docs/KUDA.zh-CN.md.
function benchmark() {
  const results = {
    32:   [[0.0055, 0.0451],   [0.0056, 0.1347]],
    128:  [[0.5485, 0.0547],   [0.6005, 0.1894]],
    512:  [[4.4403, 0.8184],   [5.0794, 1.7077]],
    1024: [[40.3662, 5.8751],  [42.6500, 9.4387]]
  };
  const size = $('#size');
  const copies = $('#copies');
  const update = () => {
    const pair = results[size.value][Number(copies.checked)];
    all('.bar').forEach((bar, i) => {
      $('i', bar).style.width = 100 * pair[i] / Math.max(...pair) + '%';
      $('b', bar).textContent = pair[i].toFixed(4) + ' ms';
    });
    $('#ratio').textContent = (pair[0] / pair[1]).toFixed(2) + '×';
    $('#verdict').textContent = (copies.checked ? '计入数据拷贝时，' : '数据常驻时，') +
      (pair[1] < pair[0] ? 'GPU' : 'CPU') + ' 计算 ' + size.value + ' 阶方阵更快。';
  };
  size.addEventListener('change', update);
  copies.addEventListener('change', update);
  update();
}
if (guide) {
  watchGuide();
} else {
  examples();
  benchmark();
  const features = $('#features');
  let showingFeatures = false;
  function trackFeatures() {
    const rect = features.getBoundingClientRect();
    const visible = rect.top <= 140 && rect.bottom > 140;
    if (visible !== showingFeatures) {
      showingFeatures = visible;
      highlightNav(visible ? 'index.html#features' : page);
    }
  }
  addEventListener('scroll', trackFeatures, { passive: true });
  addEventListener('resize', trackFeatures);
  trackFeatures();
}
