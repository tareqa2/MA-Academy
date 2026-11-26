# C:\ma-academy — folder layout

site/          Everything that goes to S3 (ma-academy-static-site). Deploy from here:
               aws s3 sync site/ s3://ma-academy-static-site/  (then CloudFront invalidation)
  index.html, favicon.ico, apple-touch-icon.png
  courses/       course pages, course.css, videos/
  basma-center/  Basma portal pages + js/
aws-setup/     Infra scripts: website-hosting, basma-auth (Cognito), basma-timesheet,
               registration-backend (lambda_function.py + setup scripts), content bucket
assets/        Source media not served by the site: images/, media/ (videos), documents/
data/leads/    Registration exports (leads.xlsx, CSV)
backups/       Dated page backups: 2026-09, 2026-10-13, 2026-10-14
_unused/       Not used by the site. Safe to delete after a look:
  duplicates/    exact copies of files that also live in aws-setup/ or course-labs/
  old-copies/    old MA-acdamy/, MA-site/, files/ copies
  course-labs/   Technion AWS course lab files (AWS/)
  misc/          old _to_delete, empty folders, __pycache__

_moves.log     record of every move made on 2026-10-14
