import json
import boto3
import os
from datetime import datetime

s3 = boto3.client('s3')
BUCKET = os.environ.get('BUCKET_NAME', 'mona-academy-leads')

def lambda_handler(event, context):
    # CORS headers for browser requests
    headers = {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Headers': 'Content-Type',
        'Access-Control-Allow-Methods': 'POST,OPTIONS',
        'Content-Type': 'application/json'
    }

    # Handle preflight OPTIONS request
    if event.get('httpMethod') == 'OPTIONS':
        return {'statusCode': 200, 'headers': headers, 'body': ''}

    try:
        # Parse incoming data
        body = json.loads(event.get('body', '{}'))

        # Build the record
        record = {
            'id':        body.get('id', str(datetime.utcnow().timestamp())),
            'timestamp': body.get('timestamp', datetime.utcnow().isoformat()),
            'firstName': body.get('firstName', ''),
            'lastName':  body.get('lastName', ''),
            'fullName':  body.get('fullName', ''),
            'phone':     body.get('phone', ''),
            'email':     body.get('email', '—'),
            'city':      body.get('city', ''),
            'diploma':   body.get('diploma', ''),
            'role':      body.get('role', '—'),
            'source':    body.get('source', 'website-form')
        }

        # ── 1. Save individual JSON record ──────────────────────────────
        # Key: registrations/2026/01/15/1234567890.json
        date_path = datetime.utcnow().strftime('%Y/%m/%d')
        individual_key = f"registrations/{date_path}/{record['id']}.json"

        s3.put_object(
            Bucket=BUCKET,
            Key=individual_key,
            Body=json.dumps(record, ensure_ascii=False, indent=2),
            ContentType='application/json; charset=utf-8'
        )

        # ── 2. Update the master all_leads.json file ────────────────────
        master_key = 'registrations/all_leads.json'
        try:
            existing = s3.get_object(Bucket=BUCKET, Key=master_key)
            all_leads = json.loads(existing['Body'].read().decode('utf-8'))
        except s3.exceptions.NoSuchKey:
            all_leads = []
        except Exception:
            all_leads = []

        all_leads.append(record)

        s3.put_object(
            Bucket=BUCKET,
            Key=master_key,
            Body=json.dumps(all_leads, ensure_ascii=False, indent=2),
            ContentType='application/json; charset=utf-8'
        )

        # ── 3. Update CSV file (opens directly in Excel) ────────────────
        csv_key = 'registrations/leads.csv'
        try:
            existing_csv = s3.get_object(Bucket=BUCKET, Key=csv_key)
            csv_content = existing_csv['Body'].read().decode('utf-8-sig')
        except Exception:
            # Create header row (UTF-8 BOM for Arabic Excel support)
            csv_content = 'ID,التاريخ,الاسم الأول,الاسم الأخير,الاسم الكامل,الهاتف,البريد الإلكتروني,المدينة,الديبلوما,الصفة المهنية\n'

        # Escape commas in fields
        def esc(v):
            v = str(v)
            if ',' in v or '"' in v or '\n' in v:
                v = '"' + v.replace('"', '""') + '"'
            return v

        row = ','.join([
            esc(record['id']),
            esc(record['timestamp'][:19].replace('T', ' ')),
            esc(record['firstName']),
            esc(record['lastName']),
            esc(record['fullName']),
            esc(record['phone']),
            esc(record['email']),
            esc(record['city']),
            esc(record['diploma']),
            esc(record['role'])
        ]) + '\n'

        csv_content += row

        s3.put_object(
            Bucket=BUCKET,
            Key=csv_key,
            Body=csv_content.encode('utf-8-sig'),  # BOM for Excel Arabic
            ContentType='text/csv; charset=utf-8'
        )

        return {
            'statusCode': 200,
            'headers': headers,
            'body': json.dumps({
                'success': True,
                'message': 'تم الحفظ بنجاح',
                'id': record['id']
            }, ensure_ascii=False)
        }

    except Exception as e:
        print(f"Error: {str(e)}")
        return {
            'statusCode': 500,
            'headers': headers,
            'body': json.dumps({
                'success': False,
                'error': str(e)
            })
        }
