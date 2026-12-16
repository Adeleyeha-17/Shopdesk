import React from 'react';

export function KindIcon({ d }) {
  return (
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path d={d} />
    </svg>
  );
}

export function Steps({ step, of, onBack, right, foot, children }) {
  return (
    <div className="app su-page">
      <div className="su">
        <div className="su-top">
          {onBack ? (
            <button type="button" className="su-back" onClick={onBack} aria-label="Back">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d="M15 5l-7 7 7 7" />
              </svg>
            </button>
          ) : (
            <div className="brand">
              <i aria-hidden="true" />
              {step ? null : 'ShopDesk'}
            </div>
          )}
          {step ? <span className="su-step">{`Step ${step} of ${of}`}</span> : <span />}
          <span className="su-right">{right}</span>
        </div>
        {step ? (
          <div className="su-bar" style={{ gridTemplateColumns: `repeat(${of}, 1fr)` }} aria-hidden="true">
            {Array.from({ length: of }, (_, i) => (
              <i key={i} className={i < step ? 'on' : ''} />
            ))}
          </div>
        ) : null}
        <main className="su-main">{children}</main>
      </div>
      {foot && (
        <div className="su-foot">
          <div className="su-foot-in">{foot}</div>
        </div>
      )}
    </div>
  );
}
