// Stands in for the shop's Ollama: one good answer for any JPEG. Its codes are wrong on purpose: a part
// number must come from the barcode, never from here. While /tmp/down exists it hangs up on everybody.
import fs from 'node:fs';
import http from 'node:http';

const answer = {
  name_en: 'Front brake pad', name_th: 'ผ้าเบรกหน้ากล่องแดง', name_th_printed: true, brand: 'Testo', category: 'เบรก',
  compat: null, compat_printed: false, part_no: 'WRONG-999', barcode: '1111111111116', unsure: [],
};
http.createServer(async (req, res) => {
  if (fs.existsSync('/tmp/down')) return req.socket.destroy();
  let body = '';
  for await (const chunk of req) body += chunk;
  const photos = JSON.parse(body).messages?.at(-1)?.images ?? [];
  const good = req.url === '/api/chat' && photos.length > 0 && photos.every((p) => p.startsWith('/9j/'));
  res.writeHead(good ? 200 : 400, { 'content-type': 'application/json' });
  res.end(JSON.stringify(good ? { message: { content: JSON.stringify(answer) } } : { error: 'no JPEG' }));
}).listen(11434);
