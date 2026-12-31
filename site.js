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

  // ---------- interactive liquid glass slider ----------
  const glassDemo = document.getElementById('glass-demo');
  const glassRange = document.getElementById('glass-range');
  const glassValue = document.getElementById('glass-value');
  if (glassDemo && glassRange && glassValue) {
    const applyGlass = (raw) => {
      const value = Math.max(0, Math.min(100, Number(raw)));
      const norm = value / 100;
      // Smooth quadratic tint curve matching the real macOS app feel
      const alpha = value >= 98 ? 0.96 : 0.04 + norm * norm * 0.90;
      const blur = value === 0 ? 0 : Math.round(Math.min(1, norm / 0.45) * 20);
      glassDemo.style.setProperty('--glass-alpha', alpha.toFixed(3));
      glassDemo.style.setProperty('--glass-blur', blur + 'px');
      glassValue.textContent = value + '%';
    };
    applyGlass(glassRange.value);
    glassRange.addEventListener('input', () => applyGlass(glassRange.value));
  }

  // ---------- stealth icon picker ----------
  const picker = document.getElementById('icon-picker');
  const stealthUse = document.getElementById('stealth-use');
  const stealthName = document.getElementById('stealth-name');
  const stealthIcon = document.querySelector('.stealth-icon');
  if (picker && stealthUse && stealthName) {
    const labels = { eye: '余光', fish: '摸鱼', wave: '微澜', dot: '圆点' };
    const selectIcon = (icon) => {
      stealthUse.setAttribute('href', '#i-' + icon);
      stealthName.textContent = labels[icon] || '余光';
      if (stealthIcon) {
        stealthIcon.style.transform = 'scale(1.12)';
        setTimeout(() => { if (stealthIcon) stealthIcon.style.transform = ''; }, 160);
      }
      picker.querySelectorAll('.icon-btn').forEach((btn) => {
        const on = btn.dataset.icon === icon;
        btn.classList.toggle('is-active', on);
        btn.setAttribute('aria-pressed', String(on));
      });
    };
    picker.querySelectorAll('.icon-btn').forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn.classList.contains('is-active')));
      btn.addEventListener('click', () => selectIcon(btn.dataset.icon));
    });
  }

  // ---------- monochrome switch ----------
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

  // ---------- watchlist group tabs ----------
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

  // ---------- chart period buttons ----------
  const periodTabs = document.getElementById('period-tabs');
  if (periodTabs) {
    const buttons = periodTabs.querySelectorAll('.ptab');
    buttons.forEach((btn) => {
      btn.addEventListener('click', () => {
        buttons.forEach((b) => b.classList.toggle('is-active', b === btn));
      });
    });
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
      }, { rootMargin: '0px 0px -6% 0px', threshold: 0.06 });
      reveals.forEach((el) => revealObserver.observe(el));
      window.setTimeout(() => reveals.forEach((el) => el.classList.add('is-visible')), 1200);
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
