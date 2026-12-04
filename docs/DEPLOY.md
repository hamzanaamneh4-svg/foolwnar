# النشر

## قاعدة البيانات (Supabase: btlwazlwdqmuwfbisnik)
- قاعدة فارغة: `scripts/build-deploy.sh` ثم تشغيل `dist/deploy.sql` مرة واحدة.
- قاعدة قائمة: تُطبَّق ملفات `supabase/migrations/NNNN_*.sql` الجديدة فقط بالترتيب (والبذور الجديدة).
- مخطط `app` مضاف لـ Exposed schemas في إعدادات الـAPI.
- مفتاح التشفير `pii_key` في Vault: **نسخة منه يجب أن تكون محفوظة خارج Supabase**.

## الموقع العام (Cloudflare Pages: foolwnar-site → foolwnar.com, www → إعادة توجيه)
1. `python3 -I scripts/build-site-worker.py`
2. رفع النشر:
   `POST /accounts/{account}/pages/projects/foolwnar-site/deployments` بحقول
   `manifest={}` و `branch=main` وملف `_worker.js` (نوع `application/javascript+module`).
الموقع كله (HTML + صور) داخل `_worker.js`، والعامل يضيف ترويسات الأمان من `web/site/_headers`.

## ما يقدر عليه الزائر
- `app.public_menu()` و `app.public_place_order(jsonb)` فقط. أي جدول أو دالة أخرى مرفوضة (مختبر).
- المفتاح المنشور بالموقع هو "publishable" وهو عام بطبيعته.
