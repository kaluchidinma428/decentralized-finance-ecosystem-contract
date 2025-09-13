;; Collateral Management System
;; Advanced risk management and liquidation engine for DeFi protocols

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u401))
(define-constant ERR_INVALID_AMOUNT (err u402))
(define-constant ERR_INSUFFICIENT_COLLATERAL (err u403))
(define-constant ERR_POSITION_NOT_FOUND (err u404))
(define-constant ERR_LIQUIDATION_NOT_ALLOWED (err u405))
(define-constant ERR_PRICE_STALE (err u406))
(define-constant ERR_INVALID_ORACLE (err u407))
(define-constant ERR_SYSTEM_PAUSED (err u408))
(define-constant ERR_INVALID_LIQUIDATOR (err u409))

;; Risk parameters
(define-constant LIQUIDATION_THRESHOLD u8500) ;; 85% in basis points
(define-constant LIQUIDATION_PENALTY u1000)   ;; 10% penalty
(define-constant MIN_COLLATERAL_RATIO u15000) ;; 150% minimum
(define-constant BASIS_POINTS u10000)
(define-constant LIQUIDATION_BONUS u500)      ;; 5% bonus for liquidators
(define-constant HEALTH_FACTOR_PRECISION u1000000)
(define-constant PRICE_STALENESS_THRESHOLD u300) ;; 5 minutes in seconds

;; Oracle configuration
(define-constant MAX_PRICE_DEVIATION u2000)   ;; 20% max deviation
(define-constant MIN_ORACLES_REQUIRED u3)     ;; Minimum 3 oracle sources

;; Data Variables
(define-data-var system-paused bool false)
(define-data-var total-liquidations uint u0)
(define-data-var total-liquidated-value uint u0)
(define-data-var liquidation-fee-rate uint u200) ;; 2% fee
(define-data-var emergency-liquidation-threshold uint u9000) ;; 90%

;; Data Maps

;; Collateral positions for risk assessment
(define-map collateral-positions
  { position-id: uint }
  {
    owner: principal,
    collateral-asset: principal,
    collateral-amount: uint,
    debt-asset: principal,
    debt-amount: uint,
    created-at: uint,
    last-updated: uint,
    liquidation-price: uint,
    health-factor: uint,
    status: (string-ascii 20)
  }
)

;; User position tracking
(define-map user-positions
  { user: principal }
  {
    position-ids: (list 100 uint),
    total-collateral-value: uint,
    total-debt-value: uint,
    average-health-factor: uint
  }
)

;; Oracle price feeds with metadata
(define-map asset-prices
  { asset: principal, oracle: principal }
  {
    price: uint,
    last-updated: uint,
    confidence: uint,
    decimals: uint,
    is-active: bool
  }
)

;; Aggregated asset prices
(define-map price-aggregates
  { asset: principal }
  {
    median-price: uint,
    average-price: uint,
    price-variance: uint,
    oracle-count: uint,
    last-updated: uint,
    is-valid: bool
  }
)

;; Liquidation events and history
(define-map liquidation-events
  { liquidation-id: uint }
  {
    position-id: uint,
    liquidator: principal,
    collateral-seized: uint,
    debt-repaid: uint,
    penalty-amount: uint,
    liquidator-bonus: uint,
    liquidation-price: uint,
    timestamp: uint
  }
)

;; Risk parameters per asset
(define-map asset-risk-params
  { asset: principal }
  {
    collateral-factor: uint,
    liquidation-threshold: uint,
    liquidation-penalty: uint,
    max-loan-amount: uint,
    is-enabled: bool,
    volatility-factor: uint
  }
)

;; Authorized liquidators
(define-map authorized-liquidators
  { liquidator: principal }
  {
    is-authorized: bool,
    total-liquidations: uint,
    performance-score: uint,
    stake-amount: uint
  }
)

;; Circuit breakers for emergency situations
(define-map circuit-breakers
  { asset: principal }
  {
    is-triggered: bool,
    trigger-price: uint,
    trigger-time: uint,
    recovery-threshold: uint
  }
)

;; Public Functions

;; Register a new collateral position
(define-public (register-position 
  (collateral-asset principal) 
  (collateral-amount uint)
  (debt-asset principal)
  (debt-amount uint)
)
  (let (
    (position-id (+ (var-get total-liquidations) u1))
    (health-factor (calculate-health-factor collateral-asset collateral-amount debt-asset debt-amount))
    (liquidation-price (calculate-liquidation-price collateral-asset debt-asset debt-amount))
  )
    (asserts! (not (var-get system-paused)) ERR_SYSTEM_PAUSED)
    (asserts! (> collateral-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (> debt-amount u0) ERR_INVALID_AMOUNT)
    (asserts! (>= health-factor HEALTH_FACTOR_PRECISION) ERR_INSUFFICIENT_COLLATERAL)
    
    ;; Register the position
    (map-set collateral-positions
      { position-id: position-id }
      {
        owner: tx-sender,
        collateral-asset: collateral-asset,
        collateral-amount: collateral-amount,
        debt-asset: debt-asset,
        debt-amount: debt-amount,
        created-at: burn-block-height,
        last-updated: burn-block-height,
        liquidation-price: liquidation-price,
        health-factor: health-factor,
        status: "active"
      }
    )
    
    ;; Update user positions
    (update-user-positions tx-sender position-id collateral-asset collateral-amount debt-asset debt-amount)
    
    (ok position-id)
  )
)

;; Update collateral position
(define-public (update-position 
  (position-id uint)
  (new-collateral-amount uint)
  (new-debt-amount uint)
)
  (let (
    (position (unwrap! (map-get? collateral-positions { position-id: position-id }) ERR_POSITION_NOT_FOUND))
    (new-health-factor (calculate-health-factor 
                        (get collateral-asset position) 
                        new-collateral-amount 
                        (get debt-asset position) 
                        new-debt-amount))
    (new-liquidation-price (calculate-liquidation-price 
                           (get collateral-asset position) 
                           (get debt-asset position) 
                           new-debt-amount))
  )
    (asserts! (is-eq (get owner position) tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (is-eq (get status position) "active") ERR_POSITION_NOT_FOUND)
    (asserts! (not (var-get system-paused)) ERR_SYSTEM_PAUSED)
    
    ;; Update position
    (map-set collateral-positions
      { position-id: position-id }
      (merge position {
        collateral-amount: new-collateral-amount,
        debt-amount: new-debt-amount,
        last-updated: burn-block-height,
        liquidation-price: new-liquidation-price,
        health-factor: new-health-factor
      })
    )
    
    (ok true)
  )
)

;; Assess collateral health and trigger liquidation if necessary
(define-public (assess-collateral-health (position-id uint))
  (let (
    (position (unwrap! (map-get? collateral-positions { position-id: position-id }) ERR_POSITION_NOT_FOUND))
    (current-health-factor (calculate-health-factor 
                           (get collateral-asset position)
                           (get collateral-amount position)
                           (get debt-asset position)
                           (get debt-amount position)))
    (liquidation-threshold-factor (* LIQUIDATION_THRESHOLD HEALTH_FACTOR_PRECISION))
  )
    (asserts! (is-eq (get status position) "active") ERR_POSITION_NOT_FOUND)
    
    ;; Update health factor
    (map-set collateral-positions
      { position-id: position-id }
      (merge position {
        health-factor: current-health-factor,
        last-updated: burn-block-height
      })
    )
    
    ;; Check if liquidation is required
    (if (< current-health-factor liquidation-threshold-factor)
      (ok { liquidation-required: true, health-factor: current-health-factor })
      (ok { liquidation-required: false, health-factor: current-health-factor })
    )
  )
)

;; Execute liquidation
(define-public (trigger-liquidation (position-id uint) (liquidator principal))
  (let (
    (position (unwrap! (map-get? collateral-positions { position-id: position-id }) ERR_POSITION_NOT_FOUND))
    (liquidator-info (unwrap! (map-get? authorized-liquidators { liquidator: liquidator }) ERR_INVALID_LIQUIDATOR))
    (current-health-factor (get health-factor position))
    (liquidation-threshold-factor (* LIQUIDATION_THRESHOLD HEALTH_FACTOR_PRECISION))
    (liquidation-id (+ (var-get total-liquidations) u1))
  )
    (asserts! (not (var-get system-paused)) ERR_SYSTEM_PAUSED)
    (asserts! (is-eq (get status position) "active") ERR_POSITION_NOT_FOUND)
    (asserts! (< current-health-factor liquidation-threshold-factor) ERR_LIQUIDATION_NOT_ALLOWED)
    (asserts! (get is-authorized liquidator-info) ERR_INVALID_LIQUIDATOR)
    
    ;; Calculate liquidation amounts
    (let (
      (collateral-to-seize (/ (* (get debt-amount position) (+ BASIS_POINTS LIQUIDATION_PENALTY)) BASIS_POINTS))
      (penalty-amount (/ (* (get debt-amount position) LIQUIDATION_PENALTY) BASIS_POINTS))
      (liquidator-bonus (/ (* penalty-amount LIQUIDATION_BONUS) BASIS_POINTS))
    )
      ;; Record liquidation event
      (map-set liquidation-events
        { liquidation-id: liquidation-id }
        {
          position-id: position-id,
          liquidator: liquidator,
          collateral-seized: collateral-to-seize,
          debt-repaid: (get debt-amount position),
          penalty-amount: penalty-amount,
          liquidator-bonus: liquidator-bonus,
          liquidation-price: (get-current-price (get collateral-asset position)),
          timestamp: burn-block-height
        }
      )
      
      ;; Mark position as liquidated
      (map-set collateral-positions
        { position-id: position-id }
        (merge position {
          status: "liquidated",
          last-updated: burn-block-height
        })
      )
      
      ;; Update liquidation statistics
      (var-set total-liquidations liquidation-id)
      (var-set total-liquidated-value (+ (var-get total-liquidated-value) collateral-to-seize))
      
      ;; Update liquidator performance
      (map-set authorized-liquidators
        { liquidator: liquidator }
        (merge liquidator-info {
          total-liquidations: (+ (get total-liquidations liquidator-info) u1)
        })
      )
      
      (ok {
        liquidation-id: liquidation-id,
        collateral-seized: collateral-to-seize,
        penalty: penalty-amount,
        bonus: liquidator-bonus
      })
    )
  )
)

;; Update price feeds from oracle
(define-public (update-price-feed 
  (asset principal) 
  (oracle principal) 
  (price uint) 
  (confidence uint)
  (decimals uint)
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (asserts! (> price u0) ERR_INVALID_AMOUNT)
    (asserts! (<= confidence BASIS_POINTS) ERR_INVALID_AMOUNT)
    
    ;; Update individual oracle price
    (map-set asset-prices
      { asset: asset, oracle: oracle }
      {
        price: price,
        last-updated: burn-block-height,
        confidence: confidence,
        decimals: decimals,
        is-active: true
      }
    )
    
    ;; Recalculate aggregate price
    (calculate-aggregate-price asset)
    
    (ok true)
  )
)

;; Add authorized liquidator
(define-public (add-authorized-liquidator (liquidator principal) (stake-amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (map-set authorized-liquidators
      { liquidator: liquidator }
      {
        is-authorized: true,
        total-liquidations: u0,
        performance-score: u1000, ;; Start with 100% score
        stake-amount: stake-amount
      }
    )
    (ok true)
  )
)

;; Emergency pause system
(define-public (pause-system)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set system-paused true)
    (ok true)
  )
)

;; Resume system
(define-public (resume-system)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set system-paused false)
    (ok true)
  )
)

;; Read-only Functions

;; Get position information
(define-read-only (get-position-info (position-id uint))
  (map-get? collateral-positions { position-id: position-id })
)

;; Get user positions
(define-read-only (get-user-positions (user principal))
  (map-get? user-positions { user: user })
)

;; Get current asset price
(define-read-only (get-current-price (asset principal))
  (let (
    (price-aggregate (map-get? price-aggregates { asset: asset }))
  )
    (if (is-some price-aggregate)
      (get median-price (unwrap-panic price-aggregate))
      u0
    )
  )
)

;; Calculate health factor for a position
(define-read-only (calculate-health-factor 
  (collateral-asset principal)
  (collateral-amount uint)
  (debt-asset principal)
  (debt-amount uint)
)
  (let (
    (collateral-value (* collateral-amount (get-current-price collateral-asset)))
    (debt-value (* debt-amount (get-current-price debt-asset)))
    (collateral-threshold-value (/ (* collateral-value LIQUIDATION_THRESHOLD) BASIS_POINTS))
  )
    (if (> debt-value u0)
      (/ (* collateral-threshold-value HEALTH_FACTOR_PRECISION) debt-value)
      HEALTH_FACTOR_PRECISION
    )
  )
)

;; Calculate liquidation price
(define-read-only (calculate-liquidation-price 
  (collateral-asset principal)
  (debt-asset principal)
  (debt-amount uint)
)
  (let (
    (debt-value (* debt-amount (get-current-price debt-asset)))
    (liquidation-ratio (/ (* LIQUIDATION_THRESHOLD BASIS_POINTS) BASIS_POINTS))
  )
    (/ debt-value liquidation-ratio)
  )
)

;; Check if position needs liquidation
(define-read-only (needs-liquidation (position-id uint))
  (let (
    (position (unwrap! (map-get? collateral-positions { position-id: position-id }) false))
    (current-health-factor (calculate-health-factor 
                           (get collateral-asset position)
                           (get collateral-amount position)
                           (get debt-asset position)
                           (get debt-amount position)))
  )
    (< current-health-factor (* LIQUIDATION_THRESHOLD HEALTH_FACTOR_PRECISION))
  )
)

;; Get liquidation event details
(define-read-only (get-liquidation-event (liquidation-id uint))
  (map-get? liquidation-events { liquidation-id: liquidation-id })
)

;; Get system statistics
(define-read-only (get-system-stats)
  {
    total-liquidations: (var-get total-liquidations),
    total-liquidated-value: (var-get total-liquidated-value),
    system-paused: (var-get system-paused),
    liquidation-fee-rate: (var-get liquidation-fee-rate)
  }
)

;; Private Functions

;; Update user position summary
(define-private (update-user-positions 
  (user principal)
  (position-id uint)
  (collateral-asset principal)
  (collateral-amount uint)
  (debt-asset principal)
  (debt-amount uint)
)
  (let (
    (current-positions (default-to 
                       { position-ids: (list), total-collateral-value: u0, total-debt-value: u0, average-health-factor: u0 }
                       (map-get? user-positions { user: user })))
    (collateral-value (* collateral-amount (get-current-price collateral-asset)))
    (debt-value (* debt-amount (get-current-price debt-asset)))
  )
    (map-set user-positions
      { user: user }
      {
        position-ids: (unwrap! (as-max-len? (append (get position-ids current-positions) position-id) u100) false),
        total-collateral-value: (+ (get total-collateral-value current-positions) collateral-value),
        total-debt-value: (+ (get total-debt-value current-positions) debt-value),
        average-health-factor: u0 ;; Simplified - should calculate weighted average
      }
    )
  )
)

;; Calculate aggregate price from multiple oracles
(define-private (calculate-aggregate-price (asset principal))
  ;; Simplified implementation - in production would implement
  ;; median calculation from multiple oracle sources
  (let (
    (sample-price (default-to { price: u100000000, last-updated: u0, confidence: u10000, decimals: u8, is-active: true }
                  (map-get? asset-prices { asset: asset, oracle: 'SP000000000000000000002Q6VF78 })))
  )
    (map-set price-aggregates
      { asset: asset }
      {
        median-price: (get price sample-price),
        average-price: (get price sample-price),
        price-variance: u0,
        oracle-count: u1,
        last-updated: burn-block-height,
        is-valid: true
      }
    )
  )
)
