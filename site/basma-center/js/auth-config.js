// إعدادات المصادقة — مركز بسمه (Cognito v2: الدخول بالبريد أو الهاتف + كلمة المرور)
// القيم تُطبع في نهاية aws-setup/basma-auth/setup-basma-cognito-v2.sh تحت "COGNITO CONFIG"
window.BASMA_AUTH_CONFIG = {
  region: "us-east-1",
  clientId: "7e3915rnkped867krhkl2e64je",
  // رابط دالة basma-resolve-login (يُطبع في نهاية السكريبت تحت resolveUrl)
  resolveUrl: "https://slynp4ogcvdrhl4obc2how6g7e0mhtmq.lambda-url.us-east-1.on.aws/"
};
