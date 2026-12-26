-- The backed-up commands may already have woken their conversations.
update triggers.wake
set ended_at = now(), outcome = 'restored', message = null
where ended_at is null;
