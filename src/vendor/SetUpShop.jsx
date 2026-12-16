import React, { useEffect, useState } from 'react';
import { supabase } from '../lib/database.js';
import { signOut } from '../lib/alerts.js';
import { errText, slugify } from '../lib/helpers.js';
import { VendorFrame } from './VendorFrame.jsx';
import { Steps, KindIcon } from '../shared/Steps.jsx';
import { KINDS, OTHER } from '../shared/kinds.js';
import {
  AccountCheck,
  OTHER_BANKS,
  POPULAR_BANKS,
  checkShop,
  cleanSlug,
  shopRow,
  slugTyping,
  useAccountCheck,
} from './shopForm.jsx';

const digits = (s) => String(s || '').replace(/\D/g, '');
const initials = (n) =>
  String(n || '')
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((w) => w[0])
    .join('')
    .toUpperCase() || 'S';

export function SetUpShop({ userId, email, onDone, isOwner }) {
  const [v, setV] = useState({
    name: '',
    slug: '',
    bank: 'OPay',
    account_number: '',
    account_name: '',
    whatsapp: '',
    sells: '',
    location: '',
    social: '',
  });
  const [kind, setKind] = useState('');
  const [step, setStep] = useState(1);
  const [agree, setAgree] = useState(false);
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [isCustomer, setIsCustomer] = useState(null);
  const [check, choose, pickBank] = useAccountCheck(v, setV);
  useEffect(() => {
    supabase.rpc('my_account').then(({ data }) => setIsCustomer(!!(data && data.customer)));
  }, []);
  useEffect(() => {
    window.scrollTo(0, 0);
    setErr('');
  }, [step]);
  const out = (
    <button className="linkbtn" onClick={signOut}>
      Sign out
    </button>
  );
  if (isCustomer === null)
    return (
      <VendorFrame>
        <p className="note">Loading…</p>
      </VendorFrame>
    );
  if (isCustomer)
    return (
      <VendorFrame right={out}>
        <section className="card">
          <h2>This email is a customer account</h2>
          <p className="note">{email} is a customer account. Use another email for your shop.</p>
          <div className="btns">
            <button className="btn small" onClick={signOut}>
              Sign out
            </button>
            <a className="linkbtn" href="/orders">
              See my orders
            </a>
          </div>
        </section>
      </VendorFrame>
    );

  const f = (k) => (e) => setV({ ...v, [k]: e.target.value });
  const row = () => {
    const wa = digits(v.whatsapp);
    return { ...v, sells: v.sells.trim() || kind, whatsapp: wa.length === 10 ? '0' + wa : v.whatsapp };
  };
  const wrong = {
    1: () =>
      !kind && v.sells.trim().length < 3
        ? 'Pick what you sell.'
        : v.name.trim().length < 2
          ? 'Enter your business name.'
          : digits(v.whatsapp).length < 10
            ? 'Enter your WhatsApp number.'
            : v.location.trim().length < 2
              ? 'Tell us where you are based.'
              : '',
    2: () => (!/^[a-z0-9-]{3,30}$/.test(cleanSlug(v.slug)) ? 'Your link name needs 3 to 30 letters or numbers.' : ''),
    3: () => checkShop(row()) || (!agree ? 'Tick the box to accept the shop rules.' : ''),
  };
  async function next() {
    const bad = wrong[step]();
    if (bad) return setErr(bad);
    if (step === 1 && !v.slug) setV((x) => ({ ...x, slug: slugify(x.name) }));
    if (step < 3) return setStep(step + 1);
    setBusy(true);
    const { error } = await supabase.from('shops').insert({ owner_id: userId, ...shopRow(row()) });
    setBusy(false);
    if (!error) return onDone();
    if (/duplicate|unique|slug_reserved/i.test(error.message)) {
      setStep(2);
      setTimeout(() => setErr('That link name is taken. Try another.'), 0);
    } else setErr(errText(error));
  }
  const foot = (
    <>
      {err && (
        <p className="err" role="alert">
          {err}
        </p>
      )}
      <button className="btn" onClick={next} disabled={busy}>
        {busy ? 'Saving…' : 'Continue'}
      </button>
    </>
  );
  const host = window.location.host;
  return (
    <Steps step={step} of={4} onBack={step > 1 ? () => setStep(step - 1) : null} right={out} foot={foot}>
      {isOwner && step === 1 && (
        <p className="note" style={{ marginTop: 0 }}>
          You’re the ShopDesk admin. Open a shop here only to test selling. <a href="/admin">Open Admin</a>
        </p>
      )}
      {step === 1 && (
        <>
          <h1>What do you sell?</h1>
          <p className="lead">Pick the closest one. You can change it later.</p>
          <div className="kinds" role="group" aria-label="What you sell">
            {[...KINDS, OTHER].map((x) => (
              <button
                key={x.k}
                type="button"
                className={'kind' + (kind === x.k ? ' on' : '')}
                aria-pressed={kind === x.k}
                onClick={() => (setKind(x.k), setErr(''))}
              >
                <KindIcon d={x.d} />
                {x.k}
              </button>
            ))}
          </div>
          <div className="field">
            <label htmlFor="sName">Business name</label>
            <input
              id="sName"
              value={v.name}
              onChange={(e) =>
                setV({ ...v, name: e.target.value, slug: v.slugTouched ? v.slug : slugify(e.target.value) })
              }
              placeholder="e.g. Rose's Perfumes"
            />
          </div>
          <div className="field">
            <label htmlFor="sSells">In a few words</label>
            <input
              id="sSells"
              value={v.sells}
              onChange={f('sells')}
              placeholder="e.g. Perfumes and body mists"
              maxLength={120}
            />
          </div>
          <div className="field">
            <label htmlFor="sWa">WhatsApp number</label>
            <div className="with-pre">
              <span className="pre">+234</span>
              <input id="sWa" inputMode="tel" value={v.whatsapp} onChange={f('whatsapp')} placeholder="803 000 0000" />
            </div>
          </div>
          <div className="field">
            <label htmlFor="sLoc">Where are you based?</label>
            <input
              id="sLoc"
              value={v.location}
              onChange={f('location')}
              placeholder="e.g. Yaba, Lagos"
              maxLength={80}
            />
          </div>
        </>
      )}
      {step === 2 && (
        <>
          <h1>Your shop link</h1>
          <p className="lead">This is what you share on WhatsApp, Instagram and TikTok.</p>
          <div className="field">
            <label htmlFor="sSlug">Link name</label>
            <div className="with-pre">
              <span className="pre">{host}/</span>
              <input
                id="sSlug"
                value={v.slug}
                autoCapitalize="none"
                spellCheck={false}
                onChange={(e) => setV({ ...v, slug: slugTyping(e.target.value), slugTouched: true })}
                placeholder="yourshop"
              />
            </div>
            {/^[a-z0-9-]{3,30}$/.test(cleanSlug(v.slug)) && <span className="su-ok">✓ Looks good</span>}
          </div>
          <div className="field">
            <label htmlFor="sSoc">
              Instagram or TikTok <span className="muted">· optional</span>
            </label>
            <input id="sSoc" value={v.social} onChange={f('social')} placeholder="@yourshop" maxLength={80} />
          </div>
          <span className="su-lbl">How customers will see it</span>
          <div className="shop-preview" aria-hidden="true">
            <div className="pc">
              <div className="av">{initials(v.name)}</div>
              <div>
                <b>{v.name || 'Your shop'}</b>
                <span>{[kind && kind !== 'Other' ? kind : v.sells, v.location].filter(Boolean).join(' · ')}</span>
                <span>
                  {host}/{cleanSlug(v.slug) || 'yourshop'}
                </span>
              </div>
            </div>
            <div className="pp">
              <i />
              <i />
              <i />
            </div>
          </div>
        </>
      )}
      {step === 3 && (
        <>
          <h1>Where you get paid</h1>
          <p className="lead">Customers pay straight into this account. ShopDesk never holds your money.</p>
          <div className="field">
            <label htmlFor="sNum">Account number</label>
            <input
              id="sNum"
              className="su-acct"
              inputMode="numeric"
              value={v.account_number}
              onChange={f('account_number')}
              maxLength={13}
              placeholder="10 digits"
            />
            {check.state !== 'ok' && <AccountCheck c={check} choose={choose} />}
          </div>
          {check.state === 'ok' ? (
            <div className="su-bank">
              <span className="tick">✓</span>
              <div>
                <b>{check.match.account_name}</b>
                <span>{check.match.bank} · found from your number</span>
              </div>
            </div>
          ) : (
            digits(v.account_number).length === 10 &&
            check.state !== 'checking' && (
              <>
                <div className="field">
                  <label htmlFor="sBank">Bank</label>
                  <select id="sBank" value={v.bank} onChange={(e) => pickBank(e.target.value)}>
                    <optgroup label="Most used">
                      {POPULAR_BANKS.map((b) => (
                        <option key={b}>{b}</option>
                      ))}
                    </optgroup>
                    <optgroup label="Banks">
                      {OTHER_BANKS.map((b) => (
                        <option key={b}>{b}</option>
                      ))}
                    </optgroup>
                    <option>Other bank</option>
                  </select>
                </div>
                <div className="field">
                  <label htmlFor="sAcct">Account name</label>
                  <input id="sAcct" value={v.account_name} onChange={f('account_name')} />
                </div>
              </>
            )
          )}
          <label className={'agree' + (agree ? ' on' : '')}>
            <input type="checkbox" checked={agree} onChange={(e) => (setAgree(e.target.checked), setErr(''))} />
            <span>
              I accept the{' '}
              <a href="/terms" target="_blank" rel="noopener">
                Terms of Use
              </a>{' '}
              and the{' '}
              <a href="/privacy#rules" target="_blank" rel="noopener">
                shop rules
              </a>
              .
            </span>
          </label>
        </>
      )}
    </Steps>
  );
}
