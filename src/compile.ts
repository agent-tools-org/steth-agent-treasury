import { execSync } from 'child_process';

function main() {
  console.log('Running forge build...');
  execSync('forge build', { stdio: 'inherit' });
  console.log('Build complete.');
}

main();