-- Automatic settlement (founder 2026-12-18), part 1: a two-week period.
-- Kept in its own migration: a new enum value cannot be used in the transaction that adds it.
alter type public.settlement_cycle add value if not exists 'biweekly' after 'weekly';
