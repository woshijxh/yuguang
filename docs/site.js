(() => {
  'use strict';

  const reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ---------- 顶部菜单 ----------
  const navToggle = document.getElementById('menu-toggle');
  const navLinks = document.getElementById('nav-links');
  const closeNav = () => {
    if (!navLinks || !navToggle) return;
    navLinks.classList.remove('open');
    navToggle.setAttribute('aria-expanded', 'false');
    navToggle.setAttribute('aria-label', '打开导航');
  };
  if (navToggle && navLinks) {
    navToggle.addEventListener('click', (event) => {
      event.stopPropagation();
      const open = navLinks.classList.toggle('open');
      navToggle.setAttribute('aria-expanded', String(open));
      navToggle.setAttribute('aria-label', open ? '关闭导航' : '打开导航');
    });
    document.addEventListener('click', (event) => {
      if (navLinks.classList.contains('open') && !navLinks.contains(event.target) && event.target !== navToggle) {
        closeNav();
      }
    });
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && navLinks.classList.contains('open')) {
        closeNav();
        navToggle.focus();
      }
    });
  }

  // ---------- 多页全屏切换引擎 ----------
  const pages = Array.from(document.querySelectorAll('.page'));
  const navTargets = Array.from(document.querySelectorAll('[data-page-target]'));
  const navAnchors = Array.from(document.querySelectorAll('.nav-links a[data-page-target]'));
  const pagerDots = Array.from(document.querySelectorAll('.pager-dot[data-page-target]'));
  const progressBar = document.getElementById('nav-progress-bar');

  let current = 0;
  let locking = false;
  let wheelAcc = 0;
  let wheelResetTimer = 0;
  const pageIds = pages.map((p) => p.id);

  const updateUI = (idx) => {
    pages.forEach((p, i) => {
      p.classList.toggle('is-active', i === idx);
      p.classList.toggle('is-past', i < idx);
      if (i === idx) p.scrollTop = 0;
    });
    navAnchors.forEach((a) => {
      a.classList.toggle('is-active', Number(a.dataset.pageTarget) === idx);
    });
    pagerDots.forEach((dot) => {
      dot.classList.toggle('is-active', Number(dot.dataset.pageTarget) === idx);
    });
    if (progressBar && pages.length > 0) {
      progressBar.style.width = `${(((idx + 1) / pages.length) * 100).toFixed(2)}%`;
    }
  };

  const goToPage = (rawIndex, updateHash = true) => {
    if (!pages.length) return;
    const idx = Math.max(0, Math.min(pages.length - 1, rawIndex));
    if (idx === current && pages[idx].classList.contains('is-active')) return;
    current = idx;
    locking = true;
    wheelAcc = 0;
    updateUI(idx);
    closeNav();
    if (updateHash && pageIds[idx] && history.replaceState) {
      history.replaceState(null, '', '#' + pageIds[idx]);
    }
    window.setTimeout(() => { locking = false; }, reduceMotion ? 120 : 680);
  };

  navTargets.forEach((el) => {
    el.addEventListener('click', (event) => {
      const raw = el.dataset.pageTarget;
      if (raw === undefined) return;
      event.preventDefault();
      goToPage(Number(raw));
    });
  });

  // 初始 hash 定位
  const initialHash = (window.location.hash || '').slice(1);
  const initialIdx = pageIds.indexOf(initialHash);
  current = initialIdx >= 0 ? initialIdx : 0;
  updateUI(current);

  // 判断当前页是否还有内部可滚动余量（小屏/手机保护）
  const canScrollInternally = (page, dir) => {
    if (!page) return false;
    if (page.scrollHeight <= page.clientHeight + 4) return false;
    if (dir > 0) return page.scrollTop + page.clientHeight < page.scrollHeight - 4;
    return page.scrollTop > 4;
  };

  // 滚轮切页
  window.addEventListener('wheel', (event) => {
    if (Math.abs(event.deltaY) < 4) return;
    // 允许在滑块等交互控件上正常操作
    if (event.target && event.target.closest('input[type="range"]')) return;
    const dir = event.deltaY > 0 ? 1 : -1;
    const activePage = pages[current];
    if (canScrollInternally(activePage, dir)) return;
    event.preventDefault();
    if (locking) return;
    wheelAcc += event.deltaY;
    window.clearTimeout(wheelResetTimer);
    wheelResetTimer = window.setTimeout(() => { wheelAcc = 0; }, 160);
    if (Math.abs(wheelAcc) >= 36) {
      goToPage(current + dir);
    }
  }, { passive: false });

  // 键盘切页
  window.addEventListener('keydown', (event) => {
    if (event.target && /^(INPUT|TEXTAREA|SELECT)$/.test(event.target.tagName)) return;
    if (event.key === 'ArrowDown' || event.key === 'PageDown') {
      event.preventDefault();
      if (!locking) goToPage(current + 1);
    } else if (event.key === 'ArrowUp' || event.key === 'PageUp') {
      event.preventDefault();
      if (!locking) goToPage(current - 1);
    } else if (event.key === 'Home') {
      event.preventDefault();
      if (!locking) goToPage(0);
    } else if (event.key === 'End') {
      event.preventDefault();
      if (!locking) goToPage(pages.length - 1);
    }
  });

  // 触控滑动切页
  let touchY = null;
  window.addEventListener('touchstart', (event) => {
    if (event.touches.length === 1) touchY = event.touches[0].clientY;
  }, { passive: true });
  window.addEventListener('touchend', (event) => {
    if (touchY === null || event.changedTouches.length !== 1) { touchY = null; return; }
    const dy = touchY - event.changedTouches[0].clientY;
    touchY = null;
    if (Math.abs(dy) < 52 || locking) return;
    const dir = dy > 0 ? 1 : -1;
    if (canScrollInternally(pages[current], dir)) return;
    goToPage(current + dir);
  }, { passive: true });

  // ---------- 全屏动态粒子背景特效 ----------
  const canvas = document.getElementById('bg-fx');
  if (canvas && !reduceMotion) {
    const ctx = canvas.getContext('2d');
    let width = 0, height = 0, dpr = 1, particles = [], raf = 0;
    const mouse = { x: -9999, y: -9999 };

    const resize = () => {
      width = window.innerWidth;
      height = window.innerHeight;
      dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.max(1, Math.floor(width * dpr));
      canvas.height = Math.max(1, Math.floor(height * dpr));
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      const count = Math.min(72, Math.max(24, Math.floor((width * height) / 22000)));
      particles = Array.from({ length: count }, () => {
        const pick = Math.random();
        const hue = pick < 0.28 ? '255,93,114' : (pick < 0.56 ? '52,217,163' : '142,200,255');
        return {
          x: Math.random() * width,
          y: Math.random() * height,
          vx: (Math.random() - 0.5) * 0.34,
          vy: (Math.random() - 0.5) * 0.34,
          r: Math.random() * 1.6 + 0.6,
          hue,
        };
      });
    };

    const step = () => {
      ctx.clearRect(0, 0, width, height);
      const linkDist = 130;
      const linkDist2 = linkDist * linkDist;
      for (let i = 0; i < particles.length; i++) {
        const p = particles[i];
        for (let j = i + 1; j < particles.length; j++) {
          const q = particles[j];
          const dx = p.x - q.x, dy = p.y - q.y;
          const d2 = dx * dx + dy * dy;
          if (d2 < linkDist2) {
            const a = (1 - Math.sqrt(d2) / linkDist) * 0.2;
            ctx.strokeStyle = `rgba(165, 200, 255, ${a.toFixed(3)})`;
            ctx.lineWidth = 0.7;
            ctx.beginPath();
            ctx.moveTo(p.x, p.y);
            ctx.lineTo(q.x, q.y);
            ctx.stroke();
          }
        }
      }
      for (const p of particles) {
        p.x += p.vx;
        p.y += p.vy;
        if (p.x < -12) p.x = width + 12;
        if (p.x > width + 12) p.x = -12;
        if (p.y < -12) p.y = height + 12;
        if (p.y > height + 12) p.y = -12;
        const dxm = p.x - mouse.x, dym = p.y - mouse.y;
        const d2m = dxm * dxm + dym * dym;
        const near = d2m < 140 * 140;
        if (near) {
          const a = (1 - Math.sqrt(d2m) / 140) * 0.36;
          ctx.strokeStyle = `rgba(${p.hue}, ${a.toFixed(3)})`;
          ctx.lineWidth = 0.85;
          ctx.beginPath();
          ctx.moveTo(p.x, p.y);
          ctx.lineTo(mouse.x, mouse.y);
          ctx.stroke();
        }
        ctx.beginPath();
        ctx.arc(p.x, p.y, p.r + (near ? 0.9 : 0), 0, Math.PI * 2);
        ctx.fillStyle = `rgba(${p.hue}, ${near ? 0.9 : 0.48})`;
        ctx.fill();
      }
      raf = window.requestAnimationFrame(step);
    };

    resize();
    step();
    window.addEventListener('resize', resize);
    window.addEventListener('pointermove', (event) => { mouse.x = event.clientX; mouse.y = event.clientY; }, { passive: true });
    document.addEventListener('pointerleave', () => { mouse.x = -9999; mouse.y = -9999; });
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) { window.cancelAnimationFrame(raf); raf = 0; }
      else if (!raf) { raf = window.requestAnimationFrame(step); }
    });
  }

  // ---------- Hero 3D 视差 ----------
  const heroVisual = document.getElementById('hero-visual');
  const heroStage = document.getElementById('hero-stage');
  if (heroVisual && heroStage && !reduceMotion) {
    heroVisual.addEventListener('pointermove', (event) => {
      const rect = heroVisual.getBoundingClientRect();
      const nx = (event.clientX - rect.left) / rect.width - 0.5;
      const ny = (event.clientY - rect.top) / rect.height - 0.5;
      heroStage.style.setProperty('--ry', `${(nx * 10).toFixed(2)}deg`);
      heroStage.style.setProperty('--rx', `${(-ny * 8).toFixed(2)}deg`);
    });
    heroVisual.addEventListener('pointerleave', () => {
      heroStage.style.setProperty('--rx', '0deg');
      heroStage.style.setProperty('--ry', '0deg');
    });
  }

  // ---------- 卡片悬停聚光 ----------
  if (!reduceMotion) {
    document.querySelectorAll('.glow').forEach((el) => {
      el.addEventListener('pointermove', (event) => {
        const rect = el.getBoundingClientRect();
        el.style.setProperty('--gx', `${(((event.clientX - rect.left) / rect.width) * 100).toFixed(1)}%`);
        el.style.setProperty('--gy', `${(((event.clientY - rect.top) / rect.height) * 100).toFixed(1)}%`);
      });
    });
  }

  // ---------- 01 液态玻璃透明度交互 ----------
  const glassDemo = document.getElementById('glass-demo');
  const glassRange = document.getElementById('glass-range');
  const glassValue = document.getElementById('glass-value');
  if (glassDemo && glassRange && glassValue) {
    const applyGlass = (raw) => {
      const value = Math.max(0, Math.min(100, Number(raw)));
      const norm = value / 100;
      const alpha = value >= 98 ? 0.96 : 0.04 + norm * norm * 0.9;
      const blur = value === 0 ? 0 : Math.round(Math.min(1, norm / 0.45) * 22);
      glassDemo.style.setProperty('--glass-alpha', alpha.toFixed(3));
      glassDemo.style.setProperty('--glass-blur', `${blur}px`);
      glassValue.textContent = `${value}%`;
    };
    applyGlass(glassRange.value);
    glassRange.addEventListener('input', () => applyGlass(glassRange.value));
  }

  // ---------- 02 摸鱼图标切换 ----------
  const picker = document.getElementById('icon-picker');
  const stealthUse = document.getElementById('stealth-use');
  const stealthName = document.getElementById('stealth-name');
  const stealthIcon = document.querySelector('.s-ic');
  if (picker && stealthUse && stealthName) {
    const labels = { eye: '余光', fish: '摸鱼', wave: '微澜', dot: '圆点' };
    const selectIcon = (icon) => {
      stealthUse.setAttribute('href', `#i-${icon}`);
      stealthName.textContent = labels[icon] || '余光';
      if (stealthIcon) {
        stealthIcon.style.transform = 'scale(1.18)';
        window.setTimeout(() => { stealthIcon.style.transform = ''; }, 180);
      }
      picker.querySelectorAll('.s-btn').forEach((btn) => {
        const on = btn.dataset.icon === icon;
        btn.classList.toggle('is-active', on);
        btn.setAttribute('aria-pressed', String(on));
      });
    };
    picker.querySelectorAll('.s-btn').forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn.classList.contains('is-active')));
      btn.addEventListener('click', () => selectIcon(btn.dataset.icon));
    });
  }

  // ---------- 03 黑白模式开关 ----------
  const monoDemo = document.getElementById('mono-demo');
  const monoToggle = document.getElementById('mono-toggle');
  const monoColorLbl = document.getElementById('mono-lbl-color');
  const monoMonoLbl = document.getElementById('mono-lbl-mono');
  if (monoDemo && monoToggle) {
    monoToggle.addEventListener('click', () => {
      const on = !monoDemo.classList.contains('is-mono');
      monoDemo.classList.toggle('is-mono', on);
      monoToggle.setAttribute('aria-checked', String(on));
      if (monoColorLbl) monoColorLbl.classList.toggle('is-on', !on);
      if (monoMonoLbl) monoMonoLbl.classList.toggle('is-on', on);
    });
  }

  // ---------- 04 分组自选切换 ----------
  const groupsDemo = document.getElementById('groups-demo');
  if (groupsDemo) {
    const tabs = groupsDemo.querySelectorAll('.gtab');
    const lists = groupsDemo.querySelectorAll('.glist');
    tabs.forEach((tab) => {
      tab.addEventListener('click', () => {
        const key = tab.dataset.group;
        tabs.forEach((t) => {
          const on = t === tab;
          t.classList.toggle('is-active', on);
          t.setAttribute('aria-selected', String(on));
        });
        lists.forEach((list) => list.classList.toggle('is-active', list.dataset.group === key));
      });
    });
  }

  // ---------- 深色模式专题页切换 ----------
  const darkSwitch = document.getElementById('dark-page-switch');
  const dmStage = document.getElementById('dm-stage');
  const dmModeName = document.getElementById('dm-mode-name');
  if (darkSwitch && dmStage) {
    const names = { dark: '深色模式', light: '浅色模式', mono: '黑白灰模式' };
    const buttons = darkSwitch.querySelectorAll('.mode-btn');
    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        const theme = btn.dataset.theme || 'dark';
        dmStage.classList.toggle('is-light', theme === 'light');
        dmStage.classList.toggle('is-mono', theme === 'mono');
        if (dmModeName) dmModeName.textContent = names[theme] || '深色模式';
        buttons.forEach((b) => b.classList.toggle('is-active', b === btn));
      });
    });
  }

  // ---------- 原生质感：深/浅预览切换（保留改动） ----------
  const bindStageTheme = (toggleId, stageId) => {
    const toggle = document.getElementById(toggleId);
    const stage = document.getElementById(stageId);
    if (!toggle || !stage) return;
    const buttons = toggle.querySelectorAll('button');
    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        const isLight = btn.dataset.theme === 'light';
        stage.classList.toggle('is-light', isLight);
        buttons.forEach((b) => b.classList.toggle('is-active', b === btn));
      });
    });
  };
  bindStageTheme('icon-theme-toggle', 'icon-stage');
  bindStageTheme('bar-theme-toggle', 'bar-stage');
})();
