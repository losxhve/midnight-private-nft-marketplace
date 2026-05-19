#!/bin/bash
# Word count verification for Bounty #229
echo "=== README.md ==="
wc -w "$HOME/Work/bounties/229-nft-marketplaces/README.md"
echo ""
echo "=== private-nft-marketplace.compact ==="
wc -l "$HOME/Work/bounties/229-nft-marketplaces/contracts/private-nft-marketplace.compact"
