#!/bin/bash
# range le dossier sortie dans la branche resultats-<os> (publique, donnees d'essai seulement)
B="resultats-$1"; T="$(mktemp -d)"
cp -r "$2"/. "$T"/ 2>/dev/null; cd "$T" || exit 1
rm -f *.exe *.recu
git init -q . && git checkout -q -b "$B" && git add -A
git -c user.name=essai -c user.email=essai@users.noreply.github.com commit -q -m "Resultats $1 $3"
git push -q -f "https://x-access-token:${JETON}@github.com/${GITHUB_REPOSITORY}.git" "$B" 2>&1 | sed 's#//[^@]*@#//#'
