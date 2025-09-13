;; Automated Lending Protocol
;; A comprehensive DeFi lending system with dynamic interest rates and collateral management

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u401))
(define-constant ERR_INSUFFICIENT_FUNDS (err u402))
(define-constant ERR_LOAN_NOT_FOUND (err u403))
(define-constant ERR_INVALID_AMOUNT (err u404))
(define-constant ERR_INSUFFICIENT_COLLATERAL (err u405))
(define-constant ERR_LOAN_ALREADY_EXISTS (err u406))
(define-constant ERR_INVALID_ASSET (err u407))
(define-constant ERR_POOL_NOT_FOUND (err u408))
(define-constant ERR_LIQUIDATION_THRESHOLD_BREACHED (err u409))

;; Base interest rate (5% in basis points)
(define-constant BASE_INTEREST_RATE u500)
;; Utilization multiplier (12% in basis points)
(define-constant UTILIZATION_MULTIPLIER u1200)
;; Maximum loan-to-value ratio (75%)
(define-constant MAX_LTV u7500)
;; Liquidation threshold (85%)
(define-constant LIQUIDATION_THRESHOLD u8500)
;; Basis points denominator
(define-constant BASIS_POINTS u10000)
;; Seconds per year for interest calculations
(define-constant SECONDS_PER_YEAR u31536000)

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-loans uint u0)
(define-data-var protocol-fees uint u0)

;; Data Maps

;; Lending pools for different assets
(define-map lending-pools
  { asset: principal }
  {
    total-supplied: uint,
    total-borrowed: uint,
    supply-index: uint,
    borrow-index: uint,
    last-updated: uint,
    interest-rate: uint
  }
)

;; User deposits in lending pools
(define-map user-deposits
  { user: principal, asset: principal }
  {
    amount: uint,
    last-updated: uint,
    supply-index: uint
  }
)

;; Individual loans
(define-map loans
  { loan-id: uint }
  {
    borrower: principal,
    collateral-asset: principal,
    collateral-amount: uint,
    borrowed-asset: principal,
    borrowed-amount: uint,
    interest-rate: uint,
    created-at: uint,
    last-updated: uint,
    borrow-index: uint,
    status: (string-ascii 20)
  }
)

;; User loan tracking
(define-map user-loans
  { user: principal }
  { active-loans: (list 50 uint) }
)

;; Asset price feeds (mock oracle)
(define-map asset-prices
  { asset: principal }
  {
    price: uint,
    last-updated: uint,
    decimals: uint
  }
)

;; User collateral balances
(define-map user-collateral
  { user: principal, asset: principal }
  {
    amount: uint,
    locked-amount: uint
  }
)

;; Public Functions

;; Initialize a new lending pool
(define-public (initialize-pool (asset principal) (initial-supply uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (is-none (map-get? lending-pools { asset: asset })) (err u409))
    (map-set lending-pools
      { asset: asset }
      {
        total-supplied: initial-supply,
        total-borrowed: u0,
        supply-index: u1000000,
        borrow-index: u1000000,
        last-updated: burn-block-height,
        interest-rate: BASE_INTEREST_RATE
      }
    )
    (ok true)
  )
)

;; Deposit collateral
(define-public (deposit-collateral (asset principal) (amount uint))
  (let (
    (current-balance (default-to { amount: u0, locked-amount: u0 }
                     (map-get? user-collateral { user: tx-sender, asset: asset })))
  )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    
    ;; Transfer tokens from user to contract (simplified)
    ;; In real implementation, use ft-transfer? for fungible tokens
    
    (map-set user-collateral
      { user: tx-sender, asset: asset }
      {
        amount: (+ (get amount current-balance) amount),
        locked-amount: (get locked-amount current-balance)
      }
    )
    (ok amount)
  )
)

;; Request a loan against collateral
(define-public (request-loan 
  (collateral-asset principal) 
  (collateral-amount uint)
  (borrowed-asset principal)
  (borrowed-amount uint)
)
  (let (
    (loan-id (+ (var-get total-loans) u1))
    (pool-data (unwrap! (map-get? lending-pools { asset: borrowed-asset }) ERR_POOL_NOT_FOUND))
    (user-collateral-balance (default-to { amount: u0, locked-amount: u0 }
                             (map-get? user-collateral { user: tx-sender, asset: collateral-asset })))
    (current-interest-rate (calculate-interest-rate borrowed-asset))
  )
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (> borrowed-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (>= (get amount user-collateral-balance) collateral-amount) ERR_INSUFFICIENT_COLLATERAL)
    (asserts! (>= (get total-supplied pool-data) borrowed-amount) ERR_INSUFFICIENT_FUNDS)
    
    ;; Check LTV ratio
    (asserts! (is-valid-ltv collateral-asset collateral-amount borrowed-asset borrowed-amount) ERR_INSUFFICIENT_COLLATERAL)
    
    ;; Lock collateral
    (map-set user-collateral
      { user: tx-sender, asset: collateral-asset }
      {
        amount: (get amount user-collateral-balance),
        locked-amount: (+ (get locked-amount user-collateral-balance) collateral-amount)
      }
    )
    
    ;; Create loan
    (map-set loans
      { loan-id: loan-id }
      {
        borrower: tx-sender,
        collateral-asset: collateral-asset,
        collateral-amount: collateral-amount,
        borrowed-asset: borrowed-asset,
        borrowed-amount: borrowed-amount,
        interest-rate: current-interest-rate,
        created-at: burn-block-height,
        last-updated: burn-block-height,
        borrow-index: (get borrow-index pool-data),
        status: "active"
      }
    )
    
    ;; Update user loans list
    (let (
      (current-loans (default-to { active-loans: (list) } 
                     (map-get? user-loans { user: tx-sender })))
    )
      (map-set user-loans
        { user: tx-sender }
        { active-loans: (unwrap! (as-max-len? (append (get active-loans current-loans) loan-id) u50) (err u500)) }
      )
    )
    
    ;; Update pool state
    (map-set lending-pools
      { asset: borrowed-asset }
      (merge pool-data {
        total-borrowed: (+ (get total-borrowed pool-data) borrowed-amount),
        last-updated: burn-block-height,
        interest-rate: current-interest-rate
      })
    )
    
    (var-set total-loans loan-id)
    (ok loan-id)
  )
)

;; Repay loan
(define-public (repay-loan (loan-id uint) (repay-amount uint))
  (let (
    (loan-data (unwrap! (map-get? loans { loan-id: loan-id }) ERR_LOAN_NOT_FOUND))
    (pool-data (unwrap! (map-get? lending-pools { asset: (get borrowed-asset loan-data) }) ERR_POOL_NOT_FOUND))
    (accrued-interest (calculate-accrued-interest loan-id))
    (total-owed (+ (get borrowed-amount loan-data) accrued-interest))
  )
    (asserts! (is-eq (get borrower loan-data) tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status loan-data) "active") ERR_LOAN_NOT_FOUND)
    (asserts! (> repay-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (<= repay-amount total-owed) ERR_INVALID_AMOUNT)
    
    ;; Full repayment
    (if (>= repay-amount total-owed)
      (begin
        ;; Unlock collateral
        (let (
          (user-collateral-balance (unwrap! (map-get? user-collateral 
                                   { user: tx-sender, asset: (get collateral-asset loan-data) }) ERR_INSUFFICIENT_COLLATERAL))
        )
          (map-set user-collateral
            { user: tx-sender, asset: (get collateral-asset loan-data) }
            {
              amount: (get amount user-collateral-balance),
              locked-amount: (- (get locked-amount user-collateral-balance) (get collateral-amount loan-data))
            }
          )
        )
        
        ;; Mark loan as repaid
        (map-set loans
          { loan-id: loan-id }
          (merge loan-data {
            status: "repaid",
            last-updated: burn-block-height
          })
        )
      )
      ;; Partial repayment - update borrowed amount
      (map-set loans
        { loan-id: loan-id }
        (merge loan-data {
          borrowed-amount: (- total-owed repay-amount),
          last-updated: burn-block-height
        })
      )
    )
    
    ;; Update pool state
    (map-set lending-pools
      { asset: (get borrowed-asset loan-data) }
      (merge pool-data {
        total-borrowed: (- (get total-borrowed pool-data) (if (<= repay-amount (get borrowed-amount loan-data)) repay-amount (get borrowed-amount loan-data))),
        last-updated: burn-block-height
      })
    )
    
    (ok repay-amount)
  )
)

;; Supply assets to lending pool
(define-public (supply-assets (asset principal) (amount uint))
  (let (
    (pool-data (unwrap! (map-get? lending-pools { asset: asset }) ERR_POOL_NOT_FOUND))
    (user-deposit (default-to { amount: u0, last-updated: u0, supply-index: u1000000 }
                  (map-get? user-deposits { user: tx-sender, asset: asset })))
  )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    
    ;; Transfer tokens to contract (simplified)
    ;; In real implementation, use ft-transfer? for fungible tokens
    
    ;; Update user deposits
    (map-set user-deposits
      { user: tx-sender, asset: asset }
      {
        amount: (+ (get amount user-deposit) amount),
        last-updated: burn-block-height,
        supply-index: (get supply-index pool-data)
      }
    )
    
    ;; Update pool state
    (map-set lending-pools
      { asset: asset }
      (merge pool-data {
        total-supplied: (+ (get total-supplied pool-data) amount),
        last-updated: burn-block-height
      })
    )
    
    (ok amount)
  )
)

;; Emergency pause function
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Unpause contract
(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Read-only Functions

;; Get loan information
(define-read-only (get-loan-info (loan-id uint))
  (map-get? loans { loan-id: loan-id })
)

;; Get pool information
(define-read-only (get-pool-info (asset principal))
  (map-get? lending-pools { asset: asset })
)

;; Get user collateral balance
(define-read-only (get-user-collateral (user principal) (asset principal))
  (map-get? user-collateral { user: user, asset: asset })
)

;; Get user deposits
(define-read-only (get-user-deposits (user principal) (asset principal))
  (map-get? user-deposits { user: user, asset: asset })
)

;; Calculate current interest rate for an asset
(define-read-only (calculate-interest-rate (asset principal))
  (let (
    (pool-data (unwrap! (map-get? lending-pools { asset: asset }) u0))
    (utilization-rate (if (> (get total-supplied pool-data) u0)
                        (/ (* (get total-borrowed pool-data) BASIS_POINTS) (get total-supplied pool-data))
                        u0))
  )
    (+ BASE_INTEREST_RATE (/ (* utilization-rate UTILIZATION_MULTIPLIER) BASIS_POINTS))
  )
)

;; Calculate accrued interest for a loan
(define-read-only (calculate-accrued-interest (loan-id uint))
  (let (
    (loan-data (unwrap! (map-get? loans { loan-id: loan-id }) u0))
    (time-elapsed (- burn-block-height (get last-updated loan-data)))
    (annual-interest (/ (* (get borrowed-amount loan-data) (get interest-rate loan-data)) BASIS_POINTS))
    ;; Simplified interest calculation (should use compound interest in production)
    (interest-per-block (/ annual-interest SECONDS_PER_YEAR))
  )
    (* interest-per-block time-elapsed)
  )
)

;; Check if loan-to-value ratio is valid
(define-read-only (is-valid-ltv (collateral-asset principal) (collateral-amount uint) (borrowed-asset principal) (borrowed-amount uint))
  (let (
    (collateral-value (get-asset-value collateral-asset collateral-amount))
    (borrowed-value (get-asset-value borrowed-asset borrowed-amount))
  )
    (<= (/ (* borrowed-value BASIS_POINTS) collateral-value) MAX_LTV)
  )
)

;; Get asset value in USD (mock implementation)
(define-read-only (get-asset-value (asset principal) (amount uint))
  (let (
    (price-data (default-to { price: u100000000, last-updated: u0, decimals: u8 }
                (map-get? asset-prices { asset: asset })))
  )
    (/ (* amount (get price price-data)) (pow u10 (get decimals price-data)))
  )
)

;; Get total protocol statistics
(define-read-only (get-protocol-stats)
  {
    total-loans: (var-get total-loans),
    protocol-fees: (var-get protocol-fees),
    contract-paused: (var-get contract-paused)
  }
)

;; Private Functions

;; Set asset price (mock oracle function)
(define-private (set-asset-price (asset principal) (price uint) (decimals uint))
  (map-set asset-prices
    { asset: asset }
    {
      price: price,
      last-updated: burn-block-height,
      decimals: decimals
    }
  )
)
