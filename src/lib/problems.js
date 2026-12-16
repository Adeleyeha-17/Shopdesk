import { naira } from './money.js';

export const KINDS = [
  ['not_arrived', "Didn't arrive"],
  ['wrong_item', 'Wrong item'],
  ['damaged', 'Damaged'],
  ['missing_item', 'Something missing'],
  ['other', 'Something else'],
];
export const kindText = (k) => (KINDS.find((x) => x[0] === k) || [k, 'Problem'])[1];

const HOURS_48 = 48 * 3600e3;
export const replyBy = (p) => new Date(new Date(p.created_at).getTime() + HOURS_48);
export const decideBy = (p) =>
  p.decide_by
    ? new Date(p.decide_by)
    : new Date(
        (p.escalated_at ? new Date(p.escalated_at).getTime() : new Date(p.created_at).getTime() + HOURS_48) + HOURS_48,
      );
export const problemState = (p) =>
  p.status === 'open' && Date.now() > replyBy(p).getTime() ? 'with_shopdesk' : p.status;
export const returnBy = (p) => new Date(new Date(p.answered_at).getTime() + 3 * 24 * 3600e3);
export const returnWaiting = (p) => p.reply === 'return' && p.status === 'answered' && !p.return_got_at;
export const isActive = (p) => ['open', 'answered', 'with_shopdesk'].includes(problemState(p));

export function replyText(p) {
  if (p.reply === 'refund') return `Refund of ${naira(p.refund_amount)}`;
  if (p.reply === 'resend') return 'Sending it again';
  if (p.reply === 'explain') return 'Explained what happened';
  if (p.reply === 'return') return `Asked for it back · refund ${naira(p.refund_amount)}`;
  return '';
}
