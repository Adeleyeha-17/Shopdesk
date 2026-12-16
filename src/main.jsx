import React from 'react';
import { createRoot } from 'react-dom/client';
import './styles.css';
import './lib/theme.js';
import { App } from './App.jsx';
import { ErrorBoundary } from './shared/ErrorBoundary.jsx';
import { OfflineBar } from './shared/OfflineBar.jsx';

createRoot(document.getElementById('root')).render(
  <ErrorBoundary>
    <OfflineBar />
    <App />
  </ErrorBoundary>,
);

window.addEventListener('unhandledrejection', (e) => console.warn('ShopDesk background error:', e.reason));

if ('serviceWorker' in navigator) {
  window.addEventListener('load', () => navigator.serviceWorker.register('/sw.js').catch(() => {}));
}
