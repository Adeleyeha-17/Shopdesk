import React from 'react';
import { goBack } from '../lib/helpers.js';

export function Page({ children, title, titleHref, right, back, tabs, kind }) {
  const Brand = titleHref ? 'a' : 'div';
  return (
    <div className={kind ? 'app ' + kind : 'app'}>
      <header className="top cust-top">
        <div className="top-row">
          <div className="top-left">
            {back && (
              <button className="back-btn" onClick={() => goBack(back)} aria-label="Back">
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="M15 5l-7 7 7 7" />
                </svg>
              </button>
            )}
            <Brand className="brand can-wrap" href={titleHref}>
              {!back && <i aria-hidden="true" />}
              {title || 'ShopDesk'}
            </Brand>
          </div>
          {right && <div className="top-actions">{right}</div>}
        </div>
      </header>
      <main className={tabs ? 'with-tabs' : undefined}>{children}</main>
      {tabs}
    </div>
  );
}
