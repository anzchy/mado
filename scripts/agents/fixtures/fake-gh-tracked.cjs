#!/usr/bin/env node
require('node:fs').writeFileSync(process.env.GH_CALLED, 'yes');
if (process.env.GH_FAIL === '1') process.exit(1);
console.log(JSON.stringify({ body: process.env.GH_BODY }));
