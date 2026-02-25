;; title: aspirational-documentation-gap
;; version: 1.0.0
;; summary: Measures the difference between README roadmap and actual implemented features
;; description: This contract tracks project documentation promises and compares them against 
;; actual implementation status, calculating a gap score to measure README-driven development inflation.

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-status (err u105))

;; Feature status constants
(define-constant status-promised u1)
(define-constant status-in-progress u2)
(define-constant status-implemented u3)
(define-constant status-abandoned u4)

;; data vars
;;
(define-data-var project-counter uint u0)
(define-data-var feature-counter uint u0)

;; data maps
;;

;; Project registry: stores basic project information
(define-map projects
  { project-id: uint }
  {
    owner: principal,
    name: (string-ascii 100),
    repo-url: (string-ascii 200),
    created-at: uint,
    total-features: uint,
    implemented-features: uint,
    gap-score: uint
  }
)

;; Feature tracking: individual features with their status
(define-map features
  { feature-id: uint }
  {
    project-id: uint,
    description: (string-utf8 500),
    status: uint,
    promised-at: uint,
    implemented-at: (optional uint),
    proof-url: (optional (string-ascii 200)),
    verified-by: (optional principal)
  }
)

;; Project lookup by owner
(define-map owner-projects
  { owner: principal }
  { project-ids: (list 50 uint) }
)

;; Feature lookup by project
(define-map project-features
  { project-id: uint }
  { feature-ids: (list 100 uint) }
)

;; Verification tracking
(define-map feature-verifications
  { feature-id: uint, verifier: principal }
  { verified: bool, timestamp: uint, notes: (string-utf8 200) }
)

;; public functions
;;

;; Register a new project for tracking
(define-public (register-project (name (string-ascii 100)) (repo-url (string-ascii 200)))
  (let
    (
      (project-id (+ (var-get project-counter) u1))
      (caller tx-sender)
    )
    (asserts! (> (len name) u0) err-invalid-input)
    (asserts! (> (len repo-url) u0) err-invalid-input)
    
    (map-set projects
      { project-id: project-id }
      {
        owner: caller,
        name: name,
        repo-url: repo-url,
        created-at: stacks-block-height,
        total-features: u0,
        implemented-features: u0,
        gap-score: u0
      }
    )
    
    ;; Update owner's project list
    (match (map-get? owner-projects { owner: caller })
      existing-data
        (map-set owner-projects
          { owner: caller }
          { project-ids: (unwrap-panic (as-max-len? (append (get project-ids existing-data) project-id) u50)) }
        )
      (map-set owner-projects
        { owner: caller }
        { project-ids: (list project-id) }
      )
    )
    
    ;; Initialize empty feature list for project
    (map-set project-features
      { project-id: project-id }
      { feature-ids: (list) }
    )
    
    (var-set project-counter project-id)
    (ok project-id)
  )
)

;; Add a documented feature promise to a project
(define-public (add-feature-promise 
  (project-id uint) 
  (description (string-utf8 500))
)
  (let
    (
      (feature-id (+ (var-get feature-counter) u1))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq caller (get owner project)) err-unauthorized)
    (asserts! (> (len description) u0) err-invalid-input)
    
    ;; Create feature record
    (map-set features
      { feature-id: feature-id }
      {
        project-id: project-id,
        description: description,
        status: status-promised,
        promised-at: stacks-block-height,
        implemented-at: none,
        proof-url: none,
        verified-by: none
      }
    )
    
    ;; Update project feature list
    (match (map-get? project-features { project-id: project-id })
      existing-features
        (map-set project-features
          { project-id: project-id }
          { feature-ids: (unwrap-panic (as-max-len? (append (get feature-ids existing-features) feature-id) u100)) }
        )
      (map-set project-features
        { project-id: project-id }
        { feature-ids: (list feature-id) }
      )
    )
    
    ;; Update project totals
    (map-set projects
      { project-id: project-id }
      (merge project { total-features: (+ (get total-features project) u1) })
    )
    
    (var-set feature-counter feature-id)
    (try! (update-gap-score project-id))
    (ok feature-id)
  )
)

;; Mark a feature as implemented with proof
(define-public (mark-feature-implemented
  (feature-id uint)
  (proof-url (string-ascii 200))
)
  (let
    (
      (feature (unwrap! (map-get? features { feature-id: feature-id }) err-not-found))
      (project-id (get project-id feature))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq caller (get owner project)) err-unauthorized)
    (asserts! (is-eq (get status feature) status-promised) err-invalid-status)
    
    ;; Update feature status
    (map-set features
      { feature-id: feature-id }
      (merge feature {
        status: status-implemented,
        implemented-at: (some stacks-block-height),
        proof-url: (some proof-url)
      })
    )
    
    ;; Update project implemented count
    (map-set projects
      { project-id: project-id }
      (merge project { implemented-features: (+ (get implemented-features project) u1) })
    )
    
    (try! (update-gap-score project-id))
    (ok true)
  )
)

;; Verify a feature implementation (community verification)
(define-public (verify-feature
  (feature-id uint)
  (verified bool)
  (notes (string-utf8 200))
)
  (let
    (
      (feature (unwrap! (map-get? features { feature-id: feature-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq (get status feature) status-implemented) err-invalid-status)
    
    (map-set feature-verifications
      { feature-id: feature-id, verifier: caller }
      {
        verified: verified,
        timestamp: stacks-block-height,
        notes: notes
      }
    )
    
    ;; Update feature verified-by if verification is positive
    (if verified
      (map-set features
        { feature-id: feature-id }
        (merge feature { verified-by: (some caller) })
      )
      true
    )
    
    (ok true)
  )
)

;; Update feature status (for project owner)
(define-public (update-feature-status
  (feature-id uint)
  (new-status uint)
)
  (let
    (
      (feature (unwrap! (map-get? features { feature-id: feature-id }) err-not-found))
      (project-id (get project-id feature))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq caller (get owner project)) err-unauthorized)
    (asserts! (or (is-eq new-status status-promised)
                  (or (is-eq new-status status-in-progress)
                      (or (is-eq new-status status-implemented)
                          (is-eq new-status status-abandoned)))) err-invalid-input)
    
    (map-set features
      { feature-id: feature-id }
      (merge feature { status: new-status })
    )
    
    (try! (update-gap-score project-id))
    (ok true)
  )
)

;; read only functions
;;

;; Get project details
(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

;; Get feature details
(define-read-only (get-feature (feature-id uint))
  (map-get? features { feature-id: feature-id })
)

;; Get all projects for an owner
(define-read-only (get-owner-projects (owner principal))
  (map-get? owner-projects { owner: owner })
)

;; Get all features for a project
(define-read-only (get-project-features (project-id uint))
  (map-get? project-features { project-id: project-id })
)

;; Get verification status for a feature
(define-read-only (get-feature-verification (feature-id uint) (verifier principal))
  (map-get? feature-verifications { feature-id: feature-id, verifier: verifier })
)

;; Calculate gap percentage (0-10000 where 10000 = 100%)
(define-read-only (calculate-gap-percentage (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project
      (let
        (
          (total (get total-features project))
          (implemented (get implemented-features project))
        )
        (if (is-eq total u0)
          (ok u0)
          (ok (/ (* (- total implemented) u10000) total))
        )
      )
    err-not-found
  )
)

;; Get project statistics
(define-read-only (get-project-stats (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project
      (ok {
        total-features: (get total-features project),
        implemented-features: (get implemented-features project),
        gap-score: (get gap-score project),
        gap-percentage: (unwrap-panic (calculate-gap-percentage project-id))
      })
    err-not-found
  )
)

;; private functions
;;

;; Update gap score for a project
(define-private (update-gap-score (project-id uint))
  (match (map-get? projects { project-id: project-id })
    project
      (let
        (
          (gap-percentage (unwrap-panic (calculate-gap-percentage project-id)))
        )
        (map-set projects
          { project-id: project-id }
          (merge project { gap-score: gap-percentage })
        )
        (ok true)
      )
    err-not-found
  )
)

