/**
 * Privacy Policy and Terms (PRD §20). Final texts (Indian law + GDPR/GCC), 7 Dec 2026.
 * v7 (22 Dec 2026): personal budget (Idle Budget Mode) and Google sign-in data added.
 * Bump LEGAL_VERSION whenever a text changes in a way users must accept again: everyone is then
 * asked to accept the new version before continuing (consent re-prompt).
 */
import ar from './ar.json';
import en from './en.json';
import hi from './hi.json';
import ur from './ur.json';

export const LEGAL_VERSION = '2026-12-v7';

export type LegalSection = { h: string; p: string[] };
export type LegalDoc = { title: string; sections: LegalSection[] };
export type LegalTexts = { draft: string; updated: string; privacy: LegalDoc; terms: LegalDoc };

const TEXTS: Record<string, LegalTexts> = { en, ar, ur, hi };

export function legalTexts(lang: string): LegalTexts {
  return TEXTS[lang] ?? en;
}
