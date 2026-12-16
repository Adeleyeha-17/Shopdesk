import React, { useState } from 'react';
import { supabase } from '../lib/database.js';
import { errText } from '../lib/helpers.js';
import { signOut } from '../lib/alerts.js';
import { AreaPicker } from './AreaPicker.jsx';
import { saveArea } from './NearYou.jsx';
import { Steps, KindIcon } from '../shared/Steps.jsx';
import { KINDS, savedLikes, saveLikes } from '../shared/kinds.js';

const QUICK = ['Yaba', 'Surulere', 'Ikeja', 'Lekki Phase 1'];

export function CustomerSetup({ userId, email, onDone }) {
  const [v, setV] = useState({ name: '', phone: '', area: '' });
  const [picking, setPicking] = useState(false);
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [step, setStep] = useState(1);
  const [likes, setLikes] = useState(savedLikes);
  async function save() {
    const ph = v.phone.replace(/\D/g, '');
    const row = {
      name: v.name.trim().slice(0, 60),
      phone: (ph.length === 10 ? '0' + ph : v.phone.trim()).slice(0, 20),
      area: v.area,
    };
    const bad =
      row.name.length < 2
        ? 'Add your name.'
        : row.phone.replace(/\D/g, '').length < 10
          ? 'Add your phone number.'
          : !row.area
            ? 'Pick your area.'
            : '';
    if (bad) {
      setErr(bad);
      return;
    }
    setBusy(true);
    setErr('');
    let { error } = await supabase.from('customers').insert({ user_id: userId, ...row });
    if (error && /duplicate|customers_pkey/i.test(error.message || ''))
      ({ error } = await supabase
        .from('customers')
        .update({ ...row, updated_at: new Date().toISOString() })
        .eq('user_id', userId));
    setBusy(false);
    if (error) {
      setErr(errText(error));
      return;
    }
    saveArea(row.area);
    setStep(2);
  }
  const out = (
    <button className="linkbtn" onClick={signOut}>
      Sign out
    </button>
  );
  if (step === 2)
    return (
      <Steps
        step={2}
        of={2}
        onBack={() => setStep(1)}
        right={out}
        foot={
          <button className="btn" onClick={() => (saveLikes(likes), onDone())}>
            Show me shops
          </button>
        }
      >
        <h1>What do you shop for?</h1>
        <p className="lead">Pick any. We’ll show those shops first.</p>
        <div className="kinds three" role="group" aria-label="What you shop for">
          {KINDS.map((x) => {
            const on = likes.includes(x.k);
            return (
              <button
                key={x.k}
                type="button"
                className={'kind' + (on ? ' on' : '')}
                aria-pressed={on}
                onClick={() => setLikes(on ? likes.filter((k) => k !== x.k) : [...likes, x.k])}
              >
                <KindIcon d={x.d} />
                {x.k}
              </button>
            );
          })}
        </div>
        <button type="button" className="linkbtn su-skip" onClick={onDone}>
          Skip for now
        </button>
      </Steps>
    );
  return (
    <>
      <Steps
        step={1}
        of={2}
        right={out}
        foot={
          <>
            {err && (
              <p className="err" role="alert">
                {err}
              </p>
            )}
            <button className="btn" onClick={save} disabled={busy}>
              {busy ? 'Saving…' : 'Continue'}
            </button>
          </>
        }
      >
        <h1>About you</h1>
        <p className="lead">So shops can reach you and deliver your orders.</p>
        <div className="field">
          <label htmlFor="suName">Your name</label>
          <input
            id="suName"
            autoComplete="name"
            value={v.name}
            onChange={(e) => setV({ ...v, name: e.target.value })}
            placeholder="e.g. Chidi Okeke"
          />
        </div>
        <div className="field">
          <label htmlFor="suPhone">Phone number</label>
          <div className="with-pre">
            <span className="pre">+234</span>
            <input
              id="suPhone"
              inputMode="tel"
              autoComplete="tel"
              value={v.phone}
              onChange={(e) => setV({ ...v, phone: e.target.value })}
              placeholder="803 123 4567"
            />
          </div>
        </div>
        <div className="field">
          <span>Your area</span>
          <button type="button" className={'pick-area' + (v.area ? '' : ' empty')} onClick={() => setPicking(true)}>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M12 21s7-6.2 7-11.5A7 7 0 0 0 5 9.5C5 14.8 12 21 12 21z" />
              <circle cx="12" cy="9.5" r="2.5" />
            </svg>
            <span>{v.area || 'Pick your area'}</span>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M6 9l6 6 6-6" />
            </svg>
          </button>
          <div className="area-quick">
            {QUICK.map((a) => (
              <button
                key={a}
                type="button"
                className={v.area === a ? 'on' : ''}
                onClick={() => (setV({ ...v, area: a }), setErr(''))}
              >
                {a}
              </button>
            ))}
          </div>
          {v.area && <span className="su-ok">✓ We’ll show you shops in {v.area} first</span>}
        </div>
        <p className="su-fine">Signed in as {email}</p>
      </Steps>
      {picking && (
        <AreaPicker value={v.area} onPick={(a) => setV((x) => ({ ...x, area: a }))} onClose={() => setPicking(false)} />
      )}
    </>
  );
}
