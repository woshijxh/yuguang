(() => {
  'use strict';

  const reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  // ---------- mobile nav ----------
  const navToggle = document.getElementById('menu-toggle');
  const navLinks = document.getElementById('nav-links');
  if (navToggle && navLinks) {
    const closeNav = () => {
      navLinks.classList.remove('open');
      navToggle.setAttribute('aria-expanded', 'false');
      navToggle.setAttribute('aria-label', '打开导航');
    };
    navToggle.addEventListener('click', () => {
      const open = navLinks.classList.toggle('open');
      navToggle.setAttribute('aria-expanded', String(open));
      navToggle.setAttribute('aria-label', open ? '关闭导航' : '打开导航');
    });
    navLinks.querySelectorAll('a').forEach((a) => a.addEventListener('click', closeNav));
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && navLinks.classList.contains('open')) {
        closeNav();
        navToggle.focus();
      }
    });
  }

  // ---------- hero particle field ----------
  const canvas = document.getElementById('hero-fx');
  if (canvas && !reduceMotion) {
    const ctx = canvas.getContext('2d');
    let width = 0, height = 0, dpr = 1;
    let particles = [];
    let raf = 0;
    let mouse = { x: -9999, y: -9999 };

    const resize = () => {
      const rect = canvas.getBoundingClientRect();
      width = rect.width;
      height = rect.height;
      dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.max(1, Math.floor(width * dpr));
      canvas.height = Math.max(1, Math.floor(height * dpr));
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      const count = Math.min(64, Math.max(20, Math.floor(width * height / 26000)));
      particles = Array.from({ length: count }, () => ({
        x: Math.random() * width,
        y: Math.random() * height,
        vx: (Math.random() - 0.5) * 0.28,
        vy: (Math.random() - 0.5) * 0.28,
        r: Math.random() * 1.5 + 0.5,
        hue: Math.random() < 0.25 ? '255,97,118' : (Math.random() < 0.5 ? '53,224,168' : '186,210,255')
      }));
    };

    const draw = () => {
      ctx.clearRect(0, 0, width, height);
      // links
      for (let i = 0; i < particles.length; i++) {
        const p = particles[i];
        for (let j = i + 1; j < particles.length; j++) {
          const q = particles[j];
          const dx = p.x - q.x, dy = p.y - q.y;
          const dist2 = dx * dx + dy * dy;
          if (dist2 < 110 * 110) {
            const alpha = (1 - Math.sqrt(dist2) / 110) * 0.17;
            ctx.strokeStyle = 'rgba(160,195,255,' + alpha.toFixed(3) + ')';
            ctx.lineWidth = 0.6;
            ctx.beginPath();
            ctx.moveTo(p.x, p.y);
            ctx.lineTo(q.x, q.y);
            ctx.stroke();
          }
        }
      }
      // dots
      for (const p of particles) {
        p.x += p.vx;
        p.y += p.vy;
        if (p.x < -10) p.x = width + 10;
        if (p.x > width + 10) p.x = -10;
        if (p.y < -10) p.y = height + 10;
        if (p.y > height + 10) p.y = -10;
        const dxm = p.x - mouse.x, dym = p.y - mouse.y;
        const near = dxm * dxm + dym * dym < 120 * 120;
        ctx.beginPath();
        ctx.arc(p.x, p.y, p.r + (near ? 0.7 : 0), 0, Math.PI * 2);
        ctx.fillStyle = 'rgba(' + p.hue + ',' + (near ? 0.85 : 0.42) + ')';
        ctx.fill();
      }
      raf = requestAnimationFrame(draw);
    };

    resize();
    draw();
    window.addEventListener('resize', resize);
    const visual = document.getElementById('hero-visual');
    if (visual) {
      visual.addEventListener('pointermove', (event) => {
        const rect = visual.getBoundingClientRect();
        mouse.x = event.clientX - rect.left;
        mouse.y = event.clientY - rect.top;
      });
      visual.addEventListener('pointerleave', () => { mouse.x = mouse.y = -9999; });
    }
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) cancelAnimationFrame(raf);
      else if (!raf) raf = requestAnimationFrame(draw);
    });
  }

  // ---------- 3D tilt on hero visual ----------
  const heroVisual = document.getElementById('hero-visual');
  const heroStage = document.getElementById('hero-stage');
  if (heroVisual && heroStage && !reduceMotion) {
    heroVisual.addEventListener('pointermove', (event) => {
      const rect = heroVisual.getBoundingClientRect();
      const nx = (event.clientX - rect.left) / rect.width - 0.5;
      const ny = (event.clientY - rect.top) / rect.height - 0.5;
      heroStage.style.setProperty('--ry', (nx * 9).toFixed(2) + 'deg');
      heroStage.style.setProperty('--rx', (-ny * 7).toFixed(2) + 'deg');
    });
    heroVisual.addEventListener('pointerleave', () => {
      heroStage.style.setProperty('--rx', '0deg');
      heroStage.style.setProperty('--ry', '0deg');
    });
  }

  // ---------- glow spotlight on cards ----------
  document.querySelectorAll('.glow').forEach((el) => {
    if (reduceMotion) return;
    el.addEventListener('pointermove', (event) => {
      const rect = el.getBoundingClientRect();
      el.style.setProperty('--mx', (((event.clientX - rect.left) / rect.width) * 100).toFixed(1) + '%');
      el.style.setProperty('--my', (((event.clientY - rect.top) / rect.height) * 100).toFixed(1) + '%');
      el.style.setProperty('--gx', (((event.clientX - rect.left) / rect.width) * 100).toFixed(1) + '%');
      el.style.setProperty('--gy', (((event.clientY - rect.top) / rect.height) * 100).toFixed(1) + '%');
    });
  });

  // ---------- interactive liquid glass slider ----------
  const glassDemo = document.getElementById('glass-demo');
  const glassRange = document.getElementById('glass-range');
  const glassValue = document.getElementById('glass-value');
  if (glassDemo && glassRange && glassValue) {
    const applyGlass = (raw) => {
      const value = Math.max(0, Math.min(100, Number(raw)));
      glassDemo.style.setProperty('--glass-alpha', (0.035 + (value / 100) * 0.92).toFixed(3));
      glassDemo.style.setProperty('--glass-blur', (value === 0 ? 0 : Math.round((value / 100) * 28)).toFixed(0) + 'px');
      glassValue.textContent = value + '%';
    };
    applyGlass(glassRange.value);
    glassRange.addEventListener('input', () => applyGlass(glassRange.value));
  }

  // ---------- stealth icon picker ----------
  const picker = document.getElementById('icon-picker');
  const fishUse = document.getElementById('fish-use');
  const fishLabel = document.getElementById('fish-label');
  const fishIcon = document.querySelector('.fish-icon');
  if (picker && fishUse && fishLabel) {
    let autoTimer = 0;
    const order = ['eye', 'fish', 'wave', 'dot'];
    const labels = { eye: '余光', fish: '摸鱼', wave: '微澜', dot: '圆点' };
    let index = 0;
    const selectIcon = (icon) => {
      fishUse.setAttribute('href', '#i-' + icon);
      fishLabel.textContent = labels[icon] || '余光';
      if (fishIcon) {
        fishIcon.style.transform = 'translateY(-2px) scale(1.12)';
        setTimeout(() => { if (fishIcon) fishIcon.style.transform = ''; }, 180);
      }
      picker.querySelectorAll('.icon-choice').forEach((btn) => {
        const on = btn.dataset.icon === icon;
        btn.classList.toggle('is-active', on);
        btn.setAttribute('aria-pressed', String(on));
      });
      index = Math.max(0, order.indexOf(icon));
    };
    picker.querySelectorAll('.icon-choice').forEach((btn) => {
      btn.setAttribute('type', 'button');
      btn.setAttribute('aria-pressed', String(btn.classList.contains('is-active')));
      btn.addEventListener('click', () => {
        clearInterval(autoTimer);
        selectIcon(btn.dataset.icon);
      });
    });
    if (!reduceMotion) {
      autoTimer = setInterval(() => {
        index = (index + 1) % order.length;
        selectIcon(order[index]);
      }, 2900);
      picker.addEventListener('pointerenter', () => clearInterval(autoTimer));
    }
  }

  // ---------- monochrome switch ----------
  const monoDemo = document.getElementById('mono-demo');
  const monoToggle = document.getElementById('mono-toggle');
  const monoColorLabel = document.getElementById('mono-color-label');
  const monoMonoLabel = document.getElementById('mono-mono-label');
  if (monoDemo && monoToggle) {
    monoToggle.addEventListener('click', () => {
      const on = !monoDemo.classList.contains('is-mono');
      monoDemo.classList.toggle('is-mono', on);
      monoToggle.setAttribute('aria-checked', String(on));
      if (monoColorLabel) monoColorLabel.classList.toggle('is-on', !on);
      if (monoMonoLabel) monoMonoLabel.classList.toggle('is-on', on);
    });
  }

  // ---------- watchlist group tabs ----------
  const groupsDemo = document.getElementById('groups-demo');
  if (groupsDemo) {
    const tabs = groupsDemo.querySelectorAll('.group-tab');
    const lists = groupsDemo.querySelectorAll('.group-list');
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

  // ---------- chart period buttons ----------
  const periodTabs = document.getElementById('period-tabs');
  if (periodTabs) {
    const buttons = periodTabs.querySelectorAll('.period');
    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        buttons.forEach((b) => b.classList.toggle('is-active', b === btn));
      });
    });
  }

  // ---------- animated counters ----------
  const counters = Array.from(document.querySelectorAll('.count'));
  const runCounter = (el) => {
    const target = Number(el.dataset.target || el.textContent);
    const decimals = Number(el.dataset.decimals || 0);
    if (reduceMotion) {
      el.textContent = target.toFixed(decimals);
      return;
    }
    const start = performance.now();
    const duration = 1100;
    const tick = (now) => {
      const t = Math.min(1, (now - start) / duration);
      const eased = 1 - Math.pow(1 - t, 3);
      el.textContent = (target * eased).toFixed(decimals);
      if (t < 1) requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  };
  if (counters.length) {
    if ('IntersectionObserver' in window) {
      const counterObserver = new IntersectionObserver((entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            runCounter(entry.target);
            counterObserver.unobserve(entry.target);
          }
        });
      }, { threshold: 0.4 });
      counters.forEach((el) => counterObserver.observe(el));
    } else {
      counters.forEach(runCounter);
    }
  }

  // ---------- reveal on scroll + guaranteed fallback ----------
  const reveals = Array.from(document.querySelectorAll('.reveal'));
  if (reveals.length) {
    if (reduceMotion || !('IntersectionObserver' in window)) {
      reveals.forEach((el) => el.classList.add('is-visible'));
    } else {
      const revealObserver = new IntersectionObserver((entries) => {
        entries.forEach((entry) => {
          if (entry.isIntersecting) {
            entry.target.classList.add('is-visible');
            revealObserver.unobserve(entry.target);
          }
        });
      }, { rootMargin: '0px 0px -7% 0px', threshold: 0.06 });
      reveals.forEach((el) => revealObserver.observe(el));
      window.setTimeout(() => reveals.forEach((el) => el.classList.add('is-visible')), 1400);
    }
  }

  // ---------- active navigation on scroll ----------
  const navAnchors = Array.from(document.querySelectorAll('.nav-links a'));
  const sections = navAnchors
    .map((a) => document.querySelector(a.getAttribute('href')))
    .filter(Boolean);
  if (sections.length && 'IntersectionObserver' in window) {
    const navObserver = new IntersectionObserver((entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          navAnchors.forEach((a) => a.classList.toggle('is-active', a.getAttribute('href') === '#' + entry.target.id));
        }
      });
    }, { rootMargin: '-38% 0px -52% 0px', threshold: 0 });
    sections.forEach((section) => navObserver.observe(section));
  }
})();
