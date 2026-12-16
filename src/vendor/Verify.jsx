import React, { useEffect, useRef, useState } from 'react';
import { supabase } from '../lib/database.js';
import { errText } from '../lib/helpers.js';
import { shrinkPhoto, uploadVerifyPhoto } from '../lib/photos.js';
import { VerifiedTick } from '../shared/VerifiedTick.jsx';
import { signOut } from '../lib/alerts.js';
import { ShopFields, checkShop, shopRow } from './shopForm.jsx';
import { Steps } from '../shared/Steps.jsx';

const nameKey = (t) =>
  String(t || '')
    .toUpperCase()
    .replace(/[^A-Z]+/g, ' ')
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .sort()
    .join(' ');
export const sameNames = (a, b) => nameKey(a) !== '' && nameKey(a) === nameKey(b);

export function VerifyCard({ shop, reloadShop, say, title = 'Get verified', sendLabel = 'Send', onChangeBank }) {
  const [idName, setIdName] = useState('');
  const [idPic, setIdPic] = useState(null);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const pick = useRef(null);
  const st = shop.verify_status || 'none';
  useEffect(() => () => idPic && URL.revokeObjectURL(idPic.url), [idPic]);

  if (st === 'verified')
    return (
      <section className="card v-done">
        <VerifiedTick size={22} />
        <strong>Verified</strong>
      </section>
    );
  if (st === 'pending')
    return (
      <section className="card">
        <h2>Checking your shop</h2>
        <p className="sub">We’ll tell you in your ShopDesk chat.</p>
      </section>
    );

  async function chooseId(e) {
    const f = e.target.files && e.target.files[0];
    e.target.value = '';
    if (!f) return;
    try {
      const blob = await shrinkPhoto(f, 1600);
      setIdPic({ blob, url: URL.createObjectURL(blob) });
      setErr('');
    } catch (x) {
      setErr(x.message);
    }
  }
  const mismatch = idName.trim().length >= 3 && !sameNames(idName, shop.account_name);
  async function send() {
    if (!sameNames(idName, shop.account_name)) {
      setErr(
        `The name on your ID must be your bank account name, ${shop.account_name}. Use a bank account in the name on your ID.`,
      );
      return;
    }
    setBusy(true);
    setErr('');
    try {
      const a = await uploadVerifyPhoto(shop.id, 'id', idPic.blob);
      const { error } = await supabase.rpc('submit_verification', {
        p_id_photo: a,
        p_selfie: null,
        p_id_name: idName.trim(),
      });
      if (error) throw error;
      say('Sent');
      reloadShop();
    } catch (x) {
      setErr(errText(x));
    }
    setBusy(false);
  }

  return (
    <section className="card">
      <h2>{title}</h2>
      <p className="sub">
        Your ID must show <strong>{shop.account_name || 'the name on your bank account'}</strong>
      </p>
      {st === 'rejected' && shop.verify_note && <p className="err">{shop.verify_note}</p>}
      <div className="field">
        <label htmlFor="vName">Your full name, as on your ID</label>
        <input
          id="vName"
          value={idName}
          autoComplete="name"
          onChange={(e) => (setIdName(e.target.value), setErr(''))}
        />
      </div>
      {mismatch && (
        <p className="err">
          This isn’t your bank account name, {shop.account_name}. Use a bank account in the name on your ID.
          {onChangeBank && (
            <>
              {' '}
              <button type="button" className="linkbtn" onClick={onChangeBank}>
                Change bank account
              </button>
            </>
          )}
        </p>
      )}
      <div className="v-tiles">
        <button type="button" className={'v-tile' + (idPic ? ' set' : '')} onClick={() => pick.current.click()}>
          {idPic ? (
            <img src={idPic.url} alt="" />
          ) : (
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="3" y="5" width="18" height="14" rx="2" />
              <circle cx="9" cy="11" r="2" />
              <path d="M6 16c.6-1.4 1.7-2 3-2s2.4.6 3 2M14 10h4M14 13h3" />
            </svg>
          )}
          <span>ID card</span>
        </button>
      </div>
      <input ref={pick} type="file" accept="image/*" hidden onChange={chooseId} />
      {err && <p className="err">{err}</p>}
      <button className="btn" disabled={!idPic || !idName.trim() || mismatch || busy} onClick={send}>
        {busy ? 'Sending…' : sendLabel}
      </button>
    </section>
  );
}

const LOCK = 'M5 11h14v10H5zM8 11V8a4 4 0 0 1 8 0v3';
const IDCARD = 'M3 5h18v14H3zM14 10h4M14 13h3';

export function VerifyStep({ shop, reloadShop }) {
  const [edit, setEdit] = useState(null);
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const [idName, setIdName] = useState('');
  const [idPic, setIdPic] = useState(null);
  const pick = useRef(null);
  const snap = useRef(null);
  useEffect(() => () => idPic && URL.revokeObjectURL(idPic.url), [idPic]);
  useEffect(() => {
    window.scrollTo(0, 0);
  }, [edit]);
  const st = shop.verify_status || 'none';
  const out = (
    <button className="linkbtn" onClick={signOut}>
      Sign out
    </button>
  );
  const editing = () =>
    setEdit({
      name: shop.name || '',
      slug: shop.slug || '',
      slugTouched: true,
      bank: shop.bank || 'OPay',
      account_number: shop.account_number || '',
      account_name: shop.account_name || '',
      whatsapp: shop.whatsapp || '',
      sells: shop.sells || '',
      location: shop.location || '',
      social: shop.social || '',
    });
  async function saveBank() {
    const bad = checkShop(edit);
    if (bad) return setErr(bad);
    setBusy(true);
    const { error } = await supabase.from('shops').update(shopRow(edit)).eq('id', shop.id);
    setBusy(false);
    if (error) return setErr(errText(error));
    setEdit(null);
    setErr('');
    reloadShop();
  }
  if (edit)
    return (
      <Steps
        step={4}
        of={4}
        onBack={() => (setEdit(null), setErr(''))}
        right={out}
        foot={
          <>
            {err && <p className="err">{err}</p>}
            <button className="btn" onClick={saveBank} disabled={busy}>
              {busy ? 'Saving…' : 'Save'}
            </button>
          </>
        }
      >
        <h1>Your shop details</h1>
        <p className="lead">Use a bank account in the name on your ID.</p>
        <ShopFields v={edit} set={setEdit} />
      </Steps>
    );
  if (st === 'pending')
    return (
      <Steps right={out}>
        <div className="id-wait">
          <span className="tick">✓</span>
          <h1>Your shop is with ShopDesk</h1>
          <p className="lead">We check it, usually within a day, and tell you in your ShopDesk chat.</p>
        </div>
      </Steps>
    );

  async function chooseId(e) {
    const f = e.target.files && e.target.files[0];
    e.target.value = '';
    if (!f) return;
    try {
      const blob = await shrinkPhoto(f, 1600);
      setIdPic({ blob, url: URL.createObjectURL(blob) });
      setErr('');
    } catch (x) {
      setErr(x.message);
    }
  }
  const typed = idName.trim().length >= 3;
  const match = sameNames(idName, shop.account_name);
  async function send() {
    if (!match) {
      setErr(`The name on your ID must be your bank account name, ${shop.account_name}.`);
      return;
    }
    setBusy(true);
    setErr('');
    try {
      const a = await uploadVerifyPhoto(shop.id, 'id', idPic.blob);
      const { error } = await supabase.rpc('submit_verification', {
        p_id_photo: a,
        p_selfie: null,
        p_id_name: idName.trim(),
      });
      if (error) throw error;
      reloadShop();
    } catch (x) {
      setErr(errText(x));
    }
    setBusy(false);
  }
  return (
    <Steps
      step={4}
      of={4}
      onBack={editing}
      right={out}
      foot={
        <>
          {err && (
            <p className="err" role="alert">
              {err}
            </p>
          )}
          <button className="btn" disabled={!idPic || !match || busy} onClick={send}>
            {busy ? 'Sending…' : 'Send my shop for approval'}
          </button>
        </>
      }
    >
      <section className="id-step">
        <h1>Verify it’s you</h1>
        <p className="lead">One photo of your ID. ShopDesk checks it, usually within a day.</p>
        {st === 'rejected' && shop.verify_note && <p className="err">{shop.verify_note}</p>}
        {!idPic && (
          <div className="id-safe">
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d={LOCK} />
            </svg>
            <div>
              <strong>Only ShopDesk sees this.</strong> Customers never see your ID. It’s only used to approve your
              shop.
            </div>
          </div>
        )}
        <div className="id-name">
          <div>
            <small>Your ID must show</small>
            <b>{shop.account_name || 'the name on your bank account'}</b>
          </div>
          <span className="su-tag">Bank name</span>
        </div>
        {idPic ? (
          <button type="button" className="id-photo" onClick={() => pick.current.click()}>
            <img src={idPic.url} alt="Your ID" />
            <span className="redo">Retake</span>
          </button>
        ) : (
          <div className="id-drop">
            <div className="ic">
              <svg viewBox="0 0 24 24" aria-hidden="true">
                <path d={IDCARD} />
                <circle cx="9" cy="11" r="2" />
                <path d="M6 16c.6-1.4 1.7-2 3-2s2.4.6 3 2" />
              </svg>
            </div>
            <b>Add a photo of your ID</b>
            <span>The whole card, clear and readable</span>
            <div className="two">
              <button type="button" className="btn small" onClick={() => snap.current.click()}>
                Take photo
              </button>
              <button type="button" className="btn small ghost" onClick={() => pick.current.click()}>
                Upload
              </button>
            </div>
          </div>
        )}
        <input ref={pick} type="file" accept="image/*" hidden onChange={chooseId} />
        <input ref={snap} type="file" accept="image/*" capture="environment" hidden onChange={chooseId} />
        <div className="field">
          <label htmlFor="vName">Your full name, as on your ID</label>
          <input
            id="vName"
            value={idName}
            autoComplete="name"
            onChange={(e) => (setIdName(e.target.value), setErr(''))}
          />
          {typed &&
            (match ? (
              <span className="su-ok">✓ Matches your bank account</span>
            ) : (
              <p className="err">
                This isn’t your bank account name, {shop.account_name}. Use a bank account in the name on your ID.{' '}
                <button type="button" className="linkbtn" onClick={editing}>
                  Change bank account
                </button>
              </p>
            ))}
        </div>
        {!idPic && (
          <>
            <span className="su-lbl">We accept</span>
            <div className="id-chips">
              <span>NIN slip</span>
              <span>Voter’s card</span>
              <span>Driver’s licence</span>
              <span>Int’l passport</span>
            </div>
            <ul className="id-tips">
              <li>
                <i>✓</i>All four corners in the photo
              </li>
              <li>
                <i>✓</i>No glare or blur
              </li>
              <li>
                <i>✓</i>Name matches your bank account
              </li>
            </ul>
          </>
        )}
      </section>
    </Steps>
  );
}
