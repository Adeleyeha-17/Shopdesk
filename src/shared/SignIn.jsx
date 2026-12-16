import React, { useEffect, useState } from 'react';
import { supabase } from '../lib/database.js';
import { errText } from '../lib/helpers.js';
import { Steps } from './Steps.jsx';

export function SignIn({ title, note, path = '/', owner = false, footer = null, compact = false, full = null }) {
  const box = compact ? 'stack-sm' : 'center';
  const [email, setEmail] = useState('');
  const [code, setCode] = useState('');
  const [step, setStep] = useState('email');
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState('');
  const [wait, setWait] = useState(0);
  useEffect(() => {
    if (!wait) return undefined;
    const t = setTimeout(() => setWait(wait - 1), 1000);
    return () => clearTimeout(t);
  }, [wait]);
  const em = email.trim().toLowerCase();
  useEffect(() => {
    if (compact) return undefined;
    const before = document.title;
    document.title = 'Sign in · ShopDesk';
    return () => {
      document.title = before;
    };
  }, [compact]);
  const Title = compact ? 'h2' : 'h1';

  async function send(e) {
    if (e) e.preventDefault();
    if (!/^\S+@\S+\.\S+$/.test(em)) {
      setErr('Enter a valid email address.');
      return;
    }
    setBusy(true);
    setErr('');
    const { error } = await supabase.auth.signInWithOtp({
      email: em,
      options: { emailRedirectTo: window.location.origin + path, shouldCreateUser: !owner },
    });
    setBusy(false);
    if (error) {
      setErr(
        owner && /signup|not allowed|not found/i.test(error.message || '')
          ? 'There is no owner account with that email.'
          : mailErr(error),
      );
      return;
    }
    setStep('code');
    setCode('');
    setWait(60);
  }

  async function verify(e, typed) {
    if (e) e.preventDefault();
    const c = (typed ?? code).replace(/\D/g, '');
    if (c.length !== 6) {
      setErr('Type the 6-digit code from the email.');
      return;
    }
    if (busy) return;
    setBusy(true);
    setErr('');
    const { error } = await supabase.auth.verifyOtp({ email: em, token: c, type: 'email' });
    setBusy(false);
    if (error)
      setErr(
        /expired|invalid|not found/i.test(error.message || '')
          ? 'Wrong or expired code. Use the newest email.'
          : mailErr(error),
      );
  }

  const codeInput = (
    <input
      id="code"
      className="code"
      inputMode="numeric"
      autoComplete="one-time-code"
      maxLength={6}
      value={code}
      aria-label="6-digit code"
      onChange={(e) => {
        const v = e.target.value.replace(/\D/g, '').slice(0, 6);
        setCode(v);
        setErr('');
        if (v.length === 6) verify(null, v);
      }}
      autoFocus
    />
  );
  const errLine = err && (
    <p className="err" role="alert">
      {err}
    </p>
  );
  if (full && step === 'code')
    return (
      <Steps
        onBack={() => (setStep('email'), setErr(''))}
        foot={
          <>
            {errLine}
            <button className="btn" disabled={busy || code.length !== 6} onClick={verify}>
              {busy ? 'Checking…' : 'Continue'}
            </button>
          </>
        }
      >
        <h1>Check your email</h1>
        <p className="lead">
          We sent a 6-digit code to <strong>{em}</strong>
        </p>
        <form onSubmit={verify} className="field">
          <div className="code-boxes">
            {Array.from({ length: 6 }, (_, i) => (
              <i key={i} className={i === code.length ? 'cur' : ''}>
                {code[i] || ''}
              </i>
            ))}
            {codeInput}
          </div>
        </form>
        <p className="note">
          Not there? Check spam, or{' '}
          <button className="linkbtn" onClick={() => send()} disabled={busy || wait > 0}>
            {wait ? `send again in 0:${String(wait).padStart(2, '0')}` : 'send a new code'}
          </button>
        </p>
      </Steps>
    );
  if (full)
    return (
      <Steps
        onBack={full.onBack}
        foot={
          <>
            {errLine}
            <button className="btn" disabled={busy} onClick={send}>
              {busy ? 'Sending…' : 'Email me a code'}
            </button>
          </>
        }
      >
        {full.hero}
        <h1>{title}</h1>
        {note && <p className="lead">{note}</p>}
        <form onSubmit={send} className="field">
          <label htmlFor="email">Email</label>
          <input
            id="email"
            type="email"
            autoComplete="email"
            autoCapitalize="none"
            spellCheck={false}
            enterKeyHint="send"
            value={email}
            onChange={(e) => (setEmail(e.target.value), setErr(''))}
            placeholder="yourname@gmail.com"
          />
        </form>
        <p className="su-note">
          <svg
            viewBox="0 0 24 24"
            aria-hidden="true"
            width="16"
            height="16"
            fill="none"
            stroke="currentColor"
            strokeWidth="1.8"
          >
            <path d="M5 11h14v10H5zM8 11V8a4 4 0 0 1 8 0v3" />
          </svg>
          No password. We email you a code.
        </p>
        {footer}
      </Steps>
    );
  if (step === 'code') {
    return (
      <div className={box}>
        <Title className={compact ? null : 'signin-title'} style={compact ? { fontSize: 16 } : null}>
          Check your email
        </Title>
        <p className="note">
          Code sent to <strong>{em}</strong>.
        </p>
        <form onSubmit={verify} className={compact ? 'stack-sm' : 'card'}>
          <div className="field">
            <label htmlFor="code">6-digit code</label>
            <input
              id="code"
              className="code"
              inputMode="numeric"
              autoComplete="one-time-code"
              maxLength={6}
              value={code}
              onChange={(e) => {
                const v = e.target.value.replace(/\D/g, '').slice(0, 6);
                setCode(v);
                setErr('');
                if (v.length === 6) verify(null, v);
              }}
              autoFocus
            />
          </div>
          {err && (
            <p className="err" role="alert">
              {err}
            </p>
          )}
          <button className="btn" disabled={busy}>
            {busy ? 'Checking…' : 'Sign in'}
          </button>
        </form>
        <div className="btns" style={{ justifyContent: 'space-between' }}>
          <button className="linkbtn" onClick={() => send()} disabled={busy || wait > 0}>
            {wait ? `Send a new code in ${wait}s` : 'Send a new code'}
          </button>
          <button
            className="linkbtn"
            onClick={() => {
              setStep('email');
              setErr('');
            }}
          >
            Use a different email
          </button>
        </div>
      </div>
    );
  }
  return (
    <div className={box}>
      <Title className={compact ? null : 'signin-title'} style={compact ? { fontSize: 16 } : null}>
        {title}
      </Title>
      {note && <p className="note">{note}</p>}
      <form onSubmit={send} className={compact ? 'stack-sm' : 'card'}>
        <div className="field">
          <label htmlFor="email">Email</label>
          <input
            id="email"
            type="email"
            autoComplete="email"
            autoCapitalize="none"
            spellCheck={false}
            enterKeyHint="send"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
            placeholder="yourname@gmail.com"
          />
        </div>
        {err && (
          <p className="err" role="alert">
            {err}
          </p>
        )}
        <button className="btn" disabled={busy}>
          {busy ? 'Sending…' : 'Email me a code'}
        </button>
      </form>
      {footer}
    </div>
  );
}

const mailErr = (e) => errText(e);
