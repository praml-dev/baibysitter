const http = require('node:http');
http.createServer((request, response) => {
  const chunks = [];
  request.on('data', chunk => chunks.push(chunk));
  request.on('end', () => {
    if (request.method !== 'POST' || request.url !== '/v1/chat/completions' ||
        request.headers.authorization !== 'Bearer ci-provider-key' ||
        JSON.parse(Buffer.concat(chunks).toString()).model !== 'fixture') {
      response.writeHead(400).end();
      return;
    }
    response.writeHead(200, {'Content-Type': 'application/json'});
    response.end(JSON.stringify({
      id: 'chatcmpl-fixture', object: 'chat.completion', created: 1, model: 'fixture',
      choices: [{index: 0, finish_reason: 'stop', message: {role: 'assistant', content: 'B9R_POC_OK'}}]
    }));
  });
}).listen(18080, '0.0.0.0');
