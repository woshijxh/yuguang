(() => {
  'use strict';

  const reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ---------- 顶部导航 & 平滑滚动（显式接管，确保点击立即生效） ----------
  const navToggle = document.getElementById('menu-toggle');
  const navLinks = document.getElementById('nav-links');
  const header = document.querySelector('.site-header');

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

  const scrollToTarget = (id) => {
    if (!id || id === 'top') {
      window.scrollTo({ top: 0, behavior: reduceMotion ? 'auto' : 'smooth' });
      return true;
    }
    const target = document.getElementById(id);
    if (!target) return false;
    const offset = (header ? header.offsetHeight : 64) + 12;
    const y = Math.max(0, target.getBoundingClientRect().top + window.scrollY - offset);
    window.scrollTo({ top: y, behavior: reduceMotion ? 'auto' : 'smooth' });
    return true;
  };

  document.querySelectorAll('a[data-scroll], a[href^="#"]').forEach((link) => {
    link.addEventListener('click', (event) => {
      const href = link.getAttribute('href') || '';
      const targetId = link.dataset.scroll || (href.startsWith('#') ? href.slice(1) : '');
      if (!targetId) return;
      if (scrollToTarget(targetId)) {
        event.preventDefault();
        closeNav();
        if (history.replaceState) {
          history.replaceState(null, '', '#' + targetId);
        }
      }
    });
  });

  // ---------- 全屏动态粒子背景特效 ----------
  const canvas = document.getElementById('bg-fx');
  if (canvas && !reduceMotion) {
    const ctx = canvas.getContext('2d');
    let width = 0;
    let height = 0;
    let dpr = 1;
    let particles = [];
    let raf = 0;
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
          const dx = p.x - q.x;
          const dy = p.y - q.y;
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

        const dxm = p.x - mouse.x;
        const dym = p.y - mouse.y;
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
    window.addEventListener('pointermove', (event) => {
      mouse.x = event.clientX;
      mouse.y = event.clientY;
    }, { passive: true });
    document.addEventListener('pointerleave', () => {
      mouse.x = -9999;
      mouse.y = -9999;
    });
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) {
        window.cancelAnimationFrame(raf);
        raf = 0;
      } else if (!raf) {
        raf = window.requestAnimationFrame(step);
      }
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

  // ---------- 06 图表周期按钮 ----------
  const periodTabs = document.getElementById('period-tabs');
  if (periodTabs) {
    const buttons = periodTabs.querySelectorAll('.ptab');
    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        buttons.forEach((b) => b.classList.toggle('is-active', b === btn));
      });
    });
  }

  // ---------- 视觉系统：深/浅预览切换 ----------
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

  // ---------- 滚动高亮顶部导航 ----------
  const navAnchors = Array.from(document.querySelectorAll('.nav-links a[href^="#"]'));
  const sections = navAnchors
    .map((a) => document.getElementById((a.getAttribute('href') || '').slice(1)))
    .filter(Boolean);
  if (sections.length && 'IntersectionObserver' in window) {
    const navObserver = new IntersectionObserver((entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          navAnchors.forEach((a) => {
            a.classList.toggle('is-active', a.getAttribute('href') === `#${entry.target.id}`);
          });
        }
      });
    }, { rootMargin: '-32% 0px -56% 0px', threshold: 0 });
    sections.forEach((section) => navObserver.observe(section));
  }
})();
